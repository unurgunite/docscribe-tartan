# frozen_string_literal: true

module Docscribe
  module Tartan
    # One file's verification answer, in the daemon's shape.
    Result = Struct.new(:file, :exit_code, :reports, :cutoffs, :transport, :warning, keyword_init: true) do
      def entry(symbol)
        reports.find { |report| report['symbol'] == symbol }
      end

      def diagnostic_codes
        reports.flat_map do |entry|
          Array(entry.dig('report', 'diagnostics')).map { |diagnostic| diagnostic['code'] }
        end
      end
    end

    # The declared and inferred types of one method, without a verdict.
    MethodTypes = Struct.new(:file, :symbol, :types, :transport, :warning, keyword_init: true)
  end
end
