# frozen_string_literal: true

require 'json'
require 'tempfile'

RSpec.describe Docscribe::Tartan::Declarations do
  def document(methods, version: 1)
    { 'schema_version' => version, 'source' => 'rbs', 'source_version' => '1.0', 'methods' => methods }
  end

  def signature(owner: 'Calc', method: 'build', class_method: false, return_type: 'String',
                params: [{ 'name' => 'name', 'type' => 'String' }])
    {
      'owner' => owner, 'method' => method, 'class_method' => class_method,
      'params' => params, 'return_type' => return_type
    }
  end

  def methods_of(source)
    ast = Docscribe::Parsing.parse(source)
    Docscribe::Tartan::MethodWalker.collect(ast)
  end

  let(:source) do
    <<~RUBY
      class Calc
        def build(name)
          name
        end

        def other
          1
        end
      end
    RUBY
  end

  it 'keeps only the signatures the file can answer for' do
    declarations = described_class.new(
      document([
                 signature,
                 signature(method: 'other', return_type: 'Integer', params: []),
                 signature(method: 'gone')
               ])
    )

    pruned = JSON.parse(declarations.document_for(methods_of(source)))

    expect(pruned['methods'].map { |method| method['method'] }).to eq(%w[build other])
    expect(pruned['methods'].first['return_type']).to eq('String')
    expect(pruned['source']).to eq('rbs')
  end

  it 'drops a signature whose parameters do not match the source' do
    declarations = described_class.new(
      document([signature(params: [{ 'name' => 'size', 'type' => 'Integer' }])])
    )

    expect(declarations.document_for(methods_of(source))).to be_nil
  end

  it 'returns nil when the document describes another file' do
    declarations = described_class.new(document([signature(owner: 'Other', method: 'build')]))

    expect(declarations.document_for(methods_of(source))).to be_nil
  end

  it 'keeps a class method apart from an instance method' do
    code = "class Calc\n  def self.build\n    1\n  end\nend\n"
    declarations = described_class.new(document([signature(class_method: true, params: [])]))

    expect(declarations.document_for(methods_of(code))).not_to be_nil
    expect(declarations.document_for(methods_of(source))).to be_nil
  end

  it 'rejects a document that is not a declarations object' do
    expect { described_class.from_json('[]') }
      .to raise_error(Docscribe::Tartan::Error, /must be a JSON object/)
    expect { described_class.from_json('{') }
      .to raise_error(Docscribe::Tartan::Error, /cannot parse declarations/)
    expect { described_class.new(document([]).merge('schema_version' => 2)) }
      .to raise_error(Docscribe::Tartan::Error, /unsupported declarations schema/)
    expect { described_class.new(document([]).merge('methods' => 'nope')) }
      .to raise_error(Docscribe::Tartan::Error, /no methods list/)
  end

  it 'drops a signature whose type is not a type expression' do
    declarations = described_class.new(
      document([signature(return_type: 'Array<String', params: [])])
    )

    expect(declarations.document_for(methods_of(source))).to be_nil
  end

  it 'reads a document from a path' do
    Tempfile.create(['declarations', '.json']) do |file|
      file.write(JSON.generate(document([signature])))
      file.flush

      declarations = described_class.load(file.path)

      expect(declarations.source_version).to eq('1.0')
      expect(declarations.document_for(methods_of(source))).not_to be_nil
    end
  end

  it 'reports a missing file' do
    expect { described_class.load('/nonexistent/declarations.json') }
      .to raise_error(Docscribe::Tartan::Error, /cannot read declarations/)
  end
end
