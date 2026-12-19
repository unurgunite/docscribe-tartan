# frozen_string_literal: true

require 'json'
require 'tempfile'

module PluginHelpers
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
    Docscribe::Tartan::CollectorPlugin.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
      client: client
    )
  end

  def build_failing_plugin(error)
    client = Object.new
    client.define_singleton_method(:verify_file) { |**| raise error }
    Docscribe::Tartan::CollectorPlugin.new(
      configuration: Docscribe::Tartan::Configuration.new,
      client: client
    )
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
    Docscribe::Tartan::CollectorPlugin.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
      client: client
    )
  end

  def build_method_plugin(results_by_symbol, calls, config: {})
    client = Object.new
    client.define_singleton_method(:verify_file) { |**| raise 'verify_file must not be called' }
    client.define_singleton_method(:verify_method) do |symbol:, **|
      calls << symbol
      results_by_symbol.fetch(symbol) { raise Docscribe::Tartan::UnknownMethodError, "no method #{symbol}" }
    end
    Docscribe::Tartan::CollectorPlugin.new(
      configuration: Docscribe::Tartan::Configuration.new(config),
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

  def with_declarations_file(methods)
    file = Tempfile.new(['declarations', '.json'])
    file.write(JSON.generate('schema_version' => 1, 'source' => 'rbs', 'methods' => methods))
    file.close
    yield file.path
  ensure
    file&.unlink
  end
end
