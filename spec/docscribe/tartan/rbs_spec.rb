# frozen_string_literal: true

require 'fileutils'
require 'stringio'
require 'tmpdir'

RSpec.describe Docscribe::Tartan::Rbs do
  def result_with(entries, cutoffs: [])
    Docscribe::Tartan::Result.new(
      file: 'lib/sample.rb', exit_code: 0, reports: entries, cutoffs: cutoffs,
      transport: :socket, warning: nil
    )
  end

  def entry(symbol, verdict:, params: [], return_type: nil, diagnostics: [])
    {
      'symbol' => symbol,
      'report' => { 'version' => 2, 'verdict' => verdict, 'diagnostics' => diagnostics, 'hypotheses' => [] },
      'types' => {
        'params' => params,
        'return_type' => return_type,
        'inferred_return_type' => return_type
      }
    }
  end

  def type(kind, **rest)
    { 'kind' => kind.to_s }.merge(rest.transform_keys(&:to_s))
  end

  def client_returning(result, captured = nil)
    client = Object.new
    client.define_singleton_method(:verify_file) do |**kwargs|
      captured&.replace(kwargs)
      result
    end
    client
  end

  it 'renders proven and conditional methods with RBS types and keeps module kinds' do
    source = <<~RUBY
      class Calc
        def build(name, limit = 1)
        end

        def total(*values, key:, flag: true, **rest, &block)
        end

        def self.flag(x)
        end
      end

      module Expirable
        def expired?
        end
      end

      def top_level
      end
    RUBY
    string = type(:string)
    int = type(:int)
    bool = type(:bool)
    array = type(:nominal, name: 'Array', args: [string])
    entries = [
      entry('Calc#build', verdict: 'proven', return_type: array,
                          params: [{ 'name' => 'name', 'type' => string }, { 'name' => 'limit', 'type' => int }]),
      entry('Calc#total', verdict: 'conditional', return_type: int,
                          params: [{ 'name' => 'values', 'type' => int }, { 'name' => 'key', 'type' => string },
                                   { 'name' => 'flag', 'type' => bool }, { 'name' => 'rest', 'type' => int }]),
      entry('Calc.flag', verdict: 'proven', return_type: bool, params: [{ 'name' => 'x', 'type' => type(:symbol) }]),
      entry('Expirable#expired?', verdict: 'cutoff', return_type: bool,
                                  diagnostics: [{ 'code' => 'tartan.vacuous_goal' }]),
      entry('top_level', verdict: 'refuted', return_type: string,
                         diagnostics: [{ 'code' => 'tartan.refuted_obligation' }])
    ]
    cutoffs = [{ 'symbol' => 'Expirable#expired?', 'reason' => 'cutoff.missing_contract' }]
    captured = {}
    client = client_returning(result_with(entries, cutoffs: cutoffs), captured)
    rbs = described_class.generate(source: source, path: 'lib/sample.rb', client: client)

    expect(captured).to include(source: source, file: 'lib/sample.rb', language: 'ruby')
    expect(rbs).to include('class Calc')
    expect(rbs).to include('# TARTAN verified: proven (Lean 4)')
    expect(rbs).to include('def build: (String name, ?Integer limit) -> Array[String]')
    expect(rbs).to include('# TARTAN verified: conditional (Lean 4)')
    expect(rbs).to include('def total: (*Integer values, key: String, ?flag: bool, **Integer rest) ')
    expect(rbs).to include('{ () -> untyped } -> Integer')
    expect(rbs).to include('def self.flag: (Symbol x) -> bool')
    expect(rbs).to include('module Expirable')
    expect(rbs).to include('# TARTAN unverified: cutoff.missing_contract')
    expect(rbs).to include('def expired?: () -> untyped')
    expect(rbs).to include('# TARTAN unverified: refuted')
    expect(rbs).to include("class Object\n  # TARTAN unverified: refuted\n  def top_level: () -> untyped")
    expect(rbs).not_to include('def top_level: () -> String')
  end

  it 'marks a method with a top return type unverified instead of claiming Object' do
    source = "def nothing\nend\n"
    entries = [entry('nothing', verdict: 'proven', return_type: type(:top))]
    rbs = described_class.generate(source: source, client: client_returning(result_with(entries)))

    expect(rbs).to include('# TARTAN unverified: proven')
    expect(rbs).to include('def nothing: () -> untyped')
  end

  it 'prunes declarations to the file before calling the client' do
    Dir.mktmpdir('rbs-declarations') do |dir|
      declarations = File.join(dir, 'declarations.json')
      document_body = {
        'schema_version' => 1, 'source' => 'sample', 'source_version' => '1',
        'methods' => [{ 'method' => 'build', 'class_method' => false,
                        'return_type' => 'Int', 'params' => [] }]
      }
      File.write(declarations, JSON.generate(document_body))
      document = nil
      empty_result = result_with([])
      fake = Object.new
      fake.define_singleton_method(:verify_file) do |**kwargs|
        document = JSON.parse(File.read(kwargs[:declarations]))
        empty_result
      end
      config = Docscribe::Tartan::Configuration.new('declarations' => declarations)
      described_class.generate(source: "def build\nend\n", path: 'lib/sample.rb', config: config, client: fake)

      expect(document['methods'].map { |method| method['method'] }).to eq(['build'])
    end
  end

  it 'prints dry-run RBS numbers without writing a file' do
    Dir.mktmpdir('rbs-dry-run') do |dir|
      source = File.join(dir, 'sample.rb')
      File.write(source, "class Calc\n  def build(name)\n  end\nend\n")
      entries = [entry('Calc#build', verdict: 'proven', return_type: type(:string),
                                     params: [{ 'name' => 'name', 'type' => type(:string) }])]
      out = StringIO.new
      err = StringIO.new
      code = Docscribe::Tartan::Rbs::CLI.new(client: client_returning(result_with(entries)), out: out, err: err)
                                        .run(['--dry-run', source])

      expect(code).to eq(0)
      expect(err.string).to eq('')
      expect(out.string).to include('def build: (String name) -> String')
      expect(File.exist?(File.join(dir, 'sig', 'sample.rbs'))).to be(false)
    end
  end

  it 'writes an RBS file under the output directory' do
    Dir.mktmpdir('rbs-write') do |dir|
      source = File.join(dir, 'sample.rb')
      File.write(source, "class Calc\n  def build\n  end\nend\n")
      entries = [entry('Calc#build', verdict: 'proven', return_type: type(:int))]
      out = StringIO.new
      code = Docscribe::Tartan::Rbs::CLI.new(client: client_returning(result_with(entries)), out: out,
                                             err: StringIO.new)
                                        .run(['--output', File.join(dir, 'sig'), source])
      output = File.join(dir, 'sig', 'sample.rbs')

      expect(code).to eq(0)
      expect(File.read(output)).to include('def build: () -> Integer')
    end
  end
end
