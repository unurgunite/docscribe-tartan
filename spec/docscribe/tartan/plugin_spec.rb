# frozen_string_literal: true

require 'stringio'

RSpec.describe Docscribe::Tartan::CollectorPlugin do
  def entry(symbol, return_type, params: [], verdict: 'proven', diagnostics: [])
    {
      'symbol' => symbol,
      'report' => report(verdict: verdict, diagnostics: diagnostics),
      'types' => {
        'params' => params,
        'return_type' => return_type,
        'inferred_return_type' => return_type
      }
    }
  end

  def report(verdict: 'proven', diagnostics: [])
    { 'version' => 2, 'verdict' => verdict, 'diagnostics' => diagnostics, 'hypotheses' => [] }
  end

  def result_with(reports, warning: nil, transport: :socket)
    Docscribe::Tartan::Result.new(
      file: 'lib/sample.rb', exit_code: 0, reports: reports, cutoffs: [],
      transport: transport, warning: warning
    )
  end

  def build_plugin(result:, config: {})
    client = Object.new
    client.define_singleton_method(:verify_file) { |**| result }
    described_class.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
      client: client
    )
  end

  def build_failing_plugin(error)
    client = Object.new
    client.define_singleton_method(:verify_file) { |**| raise error }
    described_class.new(
      configuration: Docscribe::Tartan::Configuration.new,
      client: client
    )
  end

  def inline_with(plugin, code, file: 'lib/sample.rb')
    Docscribe::Plugin::Registry.clear!
    Docscribe::Plugin::Registry.register(plugin, priority: 100)
    config = Docscribe::Config.new(
      'emit' => { 'header' => true, 'param_tags' => true, 'return_tag' => true },
      'doc' => { 'include_default_message' => true, 'include_param_documentation' => true }
    )
    Docscribe::InlineRewriter.insert_comments(code, strategy: :safe, config: config, file: file)
  end

  def build_capturing_plugin(result:, captured:, config: {})
    client = Object.new
    client.define_singleton_method(:verify_file) do |**kwargs|
      # The plugin deletes the pruned document when the call returns, so read it
      # while it still exists.
      path = kwargs[:declarations]
      captured << kwargs.merge(declarations_json: path && File.read(path))
      result
    end
    described_class.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
      client: client
    )
  end

  def with_declarations_file(methods)
    file = Tempfile.new(['declarations', '.json'])
    file.write(JSON.generate('schema_version' => 1, 'source' => 'rbs', 'methods' => methods))
    file.close
    yield file.path
  ensure
    file&.unlink
  end

  def build_method_plugin(results_by_symbol, calls, config: {})
    client = Object.new
    client.define_singleton_method(:verify_file) { |**| raise 'verify_file must not be called' }
    client.define_singleton_method(:verify_method) do |symbol:, **|
      calls << symbol
      results_by_symbol.fetch(symbol) { raise Docscribe::Tartan::UnknownMethodError, "no method #{symbol}" }
    end
    described_class.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
      client: client
    )
  end

  let(:source) do
    <<~RUBY
      class Calc
        def build(name)
          unknown_call
        end
      end
    RUBY
  end

  it 'replaces fallback types with TARTAN types and marks the method verified' do
    entries = [entry('Calc#build',
                     { 'kind' => 'nominal', 'name' => 'Array', 'args' => [{ 'kind' => 'string' }] },
                     params: [{ 'name' => 'name', 'type' => { 'kind' => 'string' } }])]
    output = inline_with(build_plugin(result: result_with(entries)), source)

    expect(output).to include('@return [Array<String>]')
    expect(output).to include('@param [String] name')
    expect(output).to include('@note Verified by TARTAN (Lean 4)')
  end

  it 'leaves documentation alone when the plugin is disabled' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    output = inline_with(build_plugin(result: result_with(entries), config: { 'enabled' => false }), source)

    expect(output).not_to include('@note Verified by TARTAN')
    expect(output).to include('@return [Object]')
  end

  it 'omits the verified tag in fallback_only mode' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    output = inline_with(build_plugin(result: result_with(entries), config: { 'mode' => 'fallback_only' }), source)

    expect(output).to include('@return [Integer]')
    expect(output).not_to include('@note Verified by TARTAN')
  end

  it 'does not duplicate the verified tag on repeated runs' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    plugin = build_plugin(result: result_with(entries))
    first = inline_with(plugin, source)
    second = inline_with(plugin, first)
    third = inline_with(plugin, second)

    expect(third).to eq(second)
    expect(third.scan('@note Verified by TARTAN').size).to eq(1)
  end

  it 'warns once when the tartan binary is missing and keeps Docscribe inference' do
    plugin = build_failing_plugin(Docscribe::Tartan::UnavailableError.new('tartan binary not found: tartan'))
    errors = StringIO.new
    original = $stderr
    begin
      $stderr = errors
      first = inline_with(plugin, source)
      second = inline_with(plugin, first)
    ensure
      $stderr = original
    end

    expect(second).to include('@return [Object]')
    # Docscribe warns about its own fallbacks on Ruby 2.7, so count only this
    # plugin's lines.
    expect(errors.string.lines.grep(/^docscribe-tartan:/).size).to eq(1)
    expect(errors.string).to include('docscribe-tartan: tartan binary not found')
  end

  it 'warns once when the daemon falls back to the CLI' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    result = result_with(entries, warning: 'tartan server unavailable (nope); using CLI fallback',
                                  transport: :cli)
    plugin = build_plugin(result: result)
    errors = StringIO.new
    original = $stderr
    begin
      $stderr = errors
      inline_with(plugin, source)
      inline_with(plugin, source)
    ensure
      $stderr = original
    end

    expect(errors.string.lines.grep(/^docscribe-tartan:/).size).to eq(1)
    expect(errors.string).to include('using CLI fallback')
  end

  it 'warns about a cutoff only in verify_all and strict modes' do
    diagnostics = [{ 'code' => 'tartan.search_limit_exceeded', 'message' => 'search limit' }]
    entries = [entry('Calc#build', { 'kind' => 'int' }, verdict: 'cutoff', diagnostics: diagnostics)]
    result = result_with(entries)

    expect { inline_with(build_plugin(result: result), source) }
      .not_to output(/TARTAN cutoff/).to_stderr
    expect { inline_with(build_plugin(result: result, config: { 'mode' => 'verify_all' }), source) }
      .to output(/TARTAN cutoff for Calc#build: search limit/).to_stderr
  end

  it 'reports a refuted obligation without overriding the method' do
    diagnostics = [{
      'code' => 'tartan.refuted_obligation', 'severity' => 'error',
      'message' => 'Int is not below String'
    }]
    entries = [entry('Calc#build', { 'kind' => 'int' }, verdict: 'refuted', diagnostics: diagnostics)]
    plugin = build_plugin(result: result_with(entries))

    expect { @output = inline_with(plugin, source) }
      .to output(/TARTAN refuted Calc#build: Int is not below String/).to_stderr
    expect(@output).to include('@return [Object]')
    expect(@output).not_to include('@note Verified by TARTAN')
  end

  it 'sends a declarations document pruned to the file it checks' do
    entries = [entry('Calc#build', { 'kind' => 'string' })]
    captured = []

    with_declarations_file([
                             {
                               'owner' => 'Calc', 'method' => 'build', 'class_method' => false,
                               'params' => [{ 'name' => 'name', 'type' => 'String' }],
                               'return_type' => 'String'
                             },
                             {
                               'owner' => 'Other', 'method' => 'build', 'class_method' => false,
                               'params' => [], 'return_type' => 'String'
                             }
                           ]) do |path|
      inline_with(build_capturing_plugin(result: result_with(entries), captured: captured,
                                         config: { 'declarations' => path }), source)
    end

    sent = JSON.parse(captured.last[:declarations_json])
    expect(sent['methods'].map { |method| method['method'] }).to eq(%w[build])
    expect(sent['methods'].first['return_type']).to eq('String')
  end

  it 'does not send a declarations document that names another file' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    captured = []

    with_declarations_file([
                             {
                               'owner' => 'Other', 'method' => 'build', 'class_method' => false,
                               'params' => [], 'return_type' => 'String'
                             }
                           ]) do |path|
      inline_with(build_capturing_plugin(result: result_with(entries), captured: captured,
                                         config: { 'declarations' => path }), source)
    end

    expect(captured.last[:declarations]).to be_nil
  end

  it 'warns once for an unreadable declarations document and checks without it' do
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    captured = []
    plugin = build_capturing_plugin(result: result_with(entries), captured: captured,
                                    config: { 'declarations' => '/nonexistent/declarations.json' })
    errors = StringIO.new
    original = $stderr
    begin
      $stderr = errors
      inline_with(plugin, source)
      inline_with(plugin, source)
    ensure
      $stderr = original
    end

    expect(captured.map { |call| call[:declarations] }).to eq([nil, nil])
    expect(errors.string.lines.grep(/^docscribe-tartan: cannot read declarations/).size).to eq(1)
  end

  it 'checks only methods with a YARD tag when method_scope is documented' do
    documented_source = <<~RUBY
      class Calc
        # @api private
        def build(name)
          unknown_call
        end

        def hidden(name)
          unknown_call
        end
      end
    RUBY
    calls = []
    entries = [entry('Calc#build', { 'kind' => 'int' },
                     params: [{ 'name' => 'name', 'type' => { 'kind' => 'string' } }])]
    plugin = build_method_plugin({ 'Calc#build' => result_with(entries) }, calls,
                                 config: { 'method_scope' => 'documented' })
    output = inline_with(plugin, documented_source)

    expect(calls).to eq(['Calc#build'])
    expect(output).to include('@return [Integer]')
    expect(output).to include('@param [String] name')
    expect(output).to include('@note Verified by TARTAN (Lean 4)')
    expect(output.scan('@note Verified by TARTAN').size).to eq(1)
  end

  it 'sends nothing when no method carries a YARD tag' do
    calls = []
    plugin = build_method_plugin({}, calls, config: { 'method_scope' => 'documented' })
    output = inline_with(plugin, <<~RUBY)
      class Calc
        def build(name)
          unknown_call
        end
      end
    RUBY

    expect(calls).to eq([])
    expect(output).not_to include('@note Verified by TARTAN')
  end

  it 'selects a multi-line YARD block and ignores prose comments with an email' do
    documented_source = <<~RUBY
      class Calc
        # Contact team@example.com when this fails.
        def build(name)
          unknown_call
        end

        # Builds a value.
        # @return [Integer]
        def total(count)
          count
        end
      end
    RUBY
    calls = []
    entries = [entry('Calc#total', { 'kind' => 'int' })]
    plugin = build_method_plugin({ 'Calc#total' => result_with(entries) }, calls,
                                 config: { 'method_scope' => 'documented' })
    output = inline_with(plugin, documented_source)

    expect(calls).to eq(['Calc#total'])
    expect(output).to include('@return [Integer]')
  end

  it 'selects methods documented with a =begin block and ignores blocks without a tag' do
    documented_source = <<~RUBY
      class Calc
      =begin
      @return [Integer]
      =end
        def build(name)
          unknown_call
        end

      =begin
      Just prose.
      =end
        def hidden(name)
          unknown_call
        end
      end
    RUBY
    calls = []
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    plugin = build_method_plugin({ 'Calc#build' => result_with(entries) }, calls,
                                 config: { 'method_scope' => 'documented' })
    output = inline_with(plugin, documented_source)

    expect(calls).to eq(['Calc#build'])
    expect(output).to include('@return [Integer]')
  end

  it 'skips a documented method the daemon does not know about and keeps the rest' do
    documented_source = <<~RUBY
      class Calc
        # @api private
        def build(name)
          unknown_call
        end

        # @return [Object]
        def missing(name)
          unknown_call
        end
      end
    RUBY
    calls = []
    entries = [entry('Calc#build', { 'kind' => 'int' })]
    plugin = build_method_plugin({ 'Calc#build' => result_with(entries) }, calls,
                                 config: { 'method_scope' => 'documented' })
    errors = StringIO.new
    original = $stderr
    begin
      $stderr = errors
      output = inline_with(plugin, documented_source)
    ensure
      $stderr = original
    end

    expect(calls).to eq(%w[Calc#build Calc#missing])
    expect(output).to include('@return [Integer]')
    expect(errors.string).to include('docscribe-tartan: no method Calc#missing')
  end
end
