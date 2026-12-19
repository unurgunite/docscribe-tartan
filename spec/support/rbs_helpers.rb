# frozen_string_literal: true

module RbsHelpers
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
end
