# frozen_string_literal: true

require 'json'
require 'open3'
require 'rubygems/version'
require 'socket'
require 'tempfile'
require 'timeout'

module Docscribe
  module Tartan
    # Talks to `tartan server` over a unix socket and falls back to the CLI
    # when the daemon is not reachable.  No call goes through a shell.
    class Client
      PROTOCOL_VERSION = 1

      attr_reader :binary_path, :socket_path, :timeout_seconds, :timeout_ms, :auto_start_server, :workspace

      def self.default_socket_path
        override = ENV['TARTAN_SOCKET']
        return override if override && !override.empty?

        base = ENV['XDG_CACHE_HOME']
        base = File.join(Dir.home, '.cache') if base.nil? || base.empty?
        File.join(base, 'tartan', 'tartan.sock')
      end

      def initialize(binary_path: 'tartan', socket_path: nil, timeout_ms: 5000, auto_start_server: true,
                     workspace: nil)
        @binary_path = binary_path.to_s
        @socket_path = socket_path.to_s.empty? ? self.class.default_socket_path : socket_path.to_s
        @workspace = workspace_path(workspace) || workspace_from_binary(@binary_path)
        effective_timeout = Tartan.env_timeout_ms || timeout_ms
        @timeout_ms = effective_timeout.to_i
        @timeout_ms = 1 unless @timeout_ms.positive?
        @timeout_seconds = timeout_seconds_for(effective_timeout)
        @auto_start_server = auto_start_server
        @started_pid = nil
        @start_attempted = false
        @next_id = 0
      end

      def ping
        rpc_unchecked('ping', nil)
      end

      def verify_source(source, file: nil, language: 'ruby', declarations: nil)
        verify_file(source: source, language: language, file: file, declarations: declarations)
      end

      def verify_file(path: nil, source: nil, language: nil, file: nil, declarations: nil)
        path = absolute_path(path)
        params = verify_params(path: path, source: source, language: language, file: file,
                               declarations: declarations)
        raw = rpc('verify', params)
        normalize_result(raw, transport: :socket)
      rescue DaemonUnavailable, TransportError => e
        fallback_verify(path: path, source: source, file: file, declarations: declarations, reason: e)
      end

      def verify_method(symbol:, path: nil, source: nil, language: nil, file: nil, declarations: nil)
        symbol = require_symbol(symbol)
        path = absolute_path(path)
        params = verify_params(path: path, source: source, language: language, file: file,
                               declarations: declarations)
        params['symbol'] = symbol
        raw = rpc('verify_method', params)
        normalize_result(raw, transport: :socket)
      rescue DaemonUnavailable, TransportError => e
        fallback_verify_method(symbol: symbol, path: path, source: source, file: file,
                               declarations: declarations, reason: e)
      rescue RpcError => e
        raise lookup_error(e, symbol) if e.code == -32_602

        raise e
      end

      def infer_method(symbol:, path: nil, source: nil, language: nil, file: nil, declarations: nil)
        symbol = require_symbol(symbol)
        path = absolute_path(path)
        params = verify_params(path: path, source: source, language: language, file: file,
                               declarations: declarations)
        params['symbol'] = symbol
        raw = rpc('infer_method', params)
        MethodTypes.new(
          file: raw['file'].to_s,
          symbol: raw['symbol'].to_s,
          types: raw['types'] || {},
          transport: :socket,
          warning: nil
        )
      rescue DaemonUnavailable, TransportError => e
        fallback_infer_method(symbol: symbol, path: path, source: source, file: file,
                              declarations: declarations, reason: e)
      rescue RpcError => e
        raise lookup_error(e, symbol) if e.code == -32_602

        raise e
      end

      def check_batch(paths, declarations: nil)
        requests = paths.map do |path|
          path = absolute_path(path)
          ['verify', verify_params(path: path, source: nil, language: nil, file: nil, declarations: declarations)]
        end
        rpc_batch(requests).map { |raw| normalize_result(raw, transport: :socket) }
      rescue DaemonUnavailable, TransportError => e
        warning = fallback_warning(e)
        paths.map do |path|
          fallback_verify(path: path, source: nil, file: nil, declarations: declarations, reason: e,
                          warning: warning)
        end
      end

      private

      def require_symbol(symbol)
        value = symbol.to_s
        raise ArgumentError, 'symbol is required' if value.empty?

        value
      end

      # The daemon resolves a relative `path` against its own working
      # directory, which is not the project when it was started for another
      # checkout, so the client always sends the file it means.
      def absolute_path(path)
        return nil if path.nil?

        File.expand_path(path.to_s)
      end

      def workspace_path(workspace)
        value = workspace.to_s
        value.empty? ? nil : File.expand_path(value)
      end

      # A binary inside a checkout already tells us where the Lean project is,
      # so `binary_path` alone is enough for the common development setup.
      def workspace_from_binary(binary_path)
        path = File.expand_path(binary_path)
        return nil unless File.file?(path)

        root = File.expand_path('..', File.dirname(path))
        lean_project?(root) ? root : nil
      end

      def timeout_seconds_for(timeout_ms)
        value = timeout_ms.to_f / 1000.0
        value.positive? ? value : 0.5
      end

      def lean_project?(dir)
        %w[lakefile.lean lakefile.toml lean/lakefile.lean lean/lakefile.toml].any? do |name|
          File.exist?(File.join(dir, name))
        end
      end

      def verify_params(path:, source:, language:, file:, declarations:)
        params = build_source_params(path, source, language, file) ||
                 raise(ArgumentError, 'path or source is required')
        params['declarations'] = declarations if declarations
        # tartan answers a request that ran past its own deadline with JSON-RPC
        # error -32000 instead of leaving the socket open, so the daemon knows
        # the same deadline the client does.
        params['timeout_ms'] = @timeout_ms
        params
      end

      def build_source_params(path, source, language, file)
        if source
          lang = language.to_s.empty? ? 'ruby' : language.to_s
          {
            'source' => source,
            'language' => lang,
            'file' => file || path || default_source_name(lang)
          }
        elsif path
          { 'path' => path }
        end
      end

      def default_source_name(language)
        language == 'crystal' ? 'source.cr' : 'source.rb'
      end

      def rpc(method, params)
        validate_requirements!
        rpc_unchecked(method, params)
      end

      def rpc_batch(requests)
        validate_requirements!
        indexed = requests.each_with_index.map do |(method, params), index|
          payload = { 'jsonrpc' => '2.0', 'id' => next_id, 'method' => method }
          payload['params'] = params unless params.nil?
          [index, payload]
        end
        responses = request_line(indexed.map(&:last))
        raise TransportError, 'tartan batch response is not an array' unless responses.is_a?(Array)

        by_id = responses.each_with_object({}) { |response, memo| memo[response['id']] = response }
        indexed.map do |index, payload|
          response = by_id[payload['id']] || raise(TransportError, "tartan batch dropped request #{index}")
          result_from_response(response)
        end
      end

      def validate_requirements!
        return @tartan_version if @version_checked

        version = daemon_version || cli_tartan_version
        ensure_supported_version!(version)
        @tartan_version = version
        @version_checked = true
      end

      def daemon_version
        raw = rpc_unchecked('ping', nil)
        return nil unless raw.is_a?(Hash)

        protocol = raw['protocol']
        if protocol && protocol.to_i != PROTOCOL_VERSION
          raise UnavailableError,
                "tartan protocol #{protocol} is not supported (expected #{PROTOCOL_VERSION})"
        end

        version = raw['version'].to_s
        version.empty? ? nil : version
      rescue DaemonUnavailable, TransportError, RpcError
        nil
      end

      def rpc_unchecked(method, params)
        payload = { 'jsonrpc' => '2.0', 'id' => next_id, 'method' => method }
        payload['params'] = params unless params.nil?
        request_line(payload)
      end

      def cli_tartan_version
        stdout, _stderr, code = run_cli('--version')
        raise UnavailableError, "tartan --version exited with #{code}" unless code.zero?

        match = stdout.match(/tartan\s+([0-9]+(?:\.[0-9]+){2})/i)
        raise UnavailableError, 'cannot read the tartan version from --version output' unless match

        match[1]
      end

      def ensure_supported_version!(version)
        return if Gem::Version.new(version) >= Gem::Version.new(MINIMUM_TARTAN_VERSION)

        raise UnavailableError,
              "tartan >= #{MINIMUM_TARTAN_VERSION} is required, got #{version}"
      rescue ArgumentError
        raise UnavailableError, "cannot parse tartan version #{version.inspect}"
      end

      def normalize_result(raw, transport:, warning: nil)
        hash = raw.is_a?(Hash) ? raw : {}
        Result.new(
          file: hash['file'].to_s,
          exit_code: hash['exit_code'].to_i,
          reports: Array(hash['reports']),
          cutoffs: Array(hash['cutoffs']),
          transport: transport,
          warning: warning
        )
      end

      def next_id
        @next_id += 1
      end

      def request_line(payload)
        perform_socket(payload)
      rescue DaemonUnavailable => e
        raise e unless @auto_start_server && !@start_attempted

        start_server!
        perform_socket(payload)
      end

      def perform_socket(payload)
        line = Timeout.timeout(@timeout_seconds) do
          socket = UNIXSocket.new(@socket_path)
          begin
            socket.write("#{JSON.generate(payload)}\n")
            socket.gets
          ensure
            socket.close
          end
        end
        raise TransportError, 'tartan server closed the connection without a response' unless line

        parsed = JSON.parse(line)
        payload.is_a?(Array) ? parsed : result_from_response(parsed)
      rescue Errno::ENOENT, Errno::ECONNREFUSED => e
        raise DaemonUnavailable, e.message
      rescue ::Timeout::Error
        raise TimeoutError, "tartan request timed out after #{@timeout_seconds}s"
      rescue JSON::ParserError
        raise TransportError, 'tartan server returned invalid JSON'
      rescue SystemCallError, IOError => e
        raise TransportError, e.message
      end

      def result_from_response(response)
        raise TransportError, 'tartan server returned a non-object response' unless response.is_a?(Hash)

        if (error = response['error'])
          code = error['code']
          message = error['message'] || 'tartan JSON-RPC error'
          raise TimeoutError, message if code == -32_000

          raise RpcError.new(message, code: code)
        end

        response['result']
      end

      def start_server!
        @start_attempted = true
        raise UnavailableError, "tartan workspace not found: #{@workspace}" if @workspace && !Dir.exist?(@workspace)

        options = { out: File::NULL, err: File::NULL }
        options[:chdir] = @workspace if @workspace
        pid = Process.spawn(@binary_path, 'server', '--socket', @socket_path, **options)
        @started_pid = pid
        register_at_exit
        wait_for_server(pid)
      rescue Errno::ENOENT
        raise UnavailableError, "tartan binary not found: #{@binary_path}"
      end

      def wait_for_server(pid)
        deadline = monotonic_now + @timeout_seconds
        loop do
          return if socket_ready?

          if Process.waitpid(pid, Process::WNOHANG)
            @started_pid = nil
            raise DaemonUnavailable, 'tartan server exited before listening'
          end
          if monotonic_now >= deadline
            stop_started_server
            raise DaemonUnavailable, "tartan server did not listen on #{@socket_path} in time"
          end
          sleep 0.02
        end
      end

      def socket_ready?
        Timeout.timeout(0.2) do
          socket = UNIXSocket.new(@socket_path)
          socket.close
          true
        end
      rescue StandardError
        false
      end

      def register_at_exit
        return if @at_exit_registered

        @at_exit_registered = true
        at_exit { stop_started_server }
      end

      def stop_started_server
        pid = @started_pid
        return unless pid

        @started_pid = nil
        Process.kill('TERM', pid)
        sleep 0.02
        Process.kill('KILL', pid)
        Process.waitpid(pid)
      rescue Errno::ECHILD, Errno::ESRCH, Errno::EPERM
        nil
      end

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def fallback_verify_method(symbol:, path:, source:, file:, declarations:, reason:)
        data = cli_file(path: path, source: source, file: file, declarations: declarations)
        index = method_index(data[:methods], symbol, data[:name])
        entry = cli_entry(data[:methods][index], index, data[:reports])
        Result.new(
          file: data[:name],
          exit_code: data[:exit_code],
          reports: entry ? [entry] : [],
          cutoffs: [],
          transport: :cli,
          warning: fallback_warning(reason)
        )
      end

      def fallback_infer_method(symbol:, path:, source:, file:, declarations:, reason:)
        data = cli_file(path: path, source: source, file: file, declarations: declarations)
        method = data[:methods][method_index(data[:methods], symbol, data[:name])]
        MethodTypes.new(
          file: data[:name],
          symbol: symbol_for_method(method),
          types: cli_types(method),
          transport: :cli,
          warning: fallback_warning(reason)
        )
      end

      def lookup_error(error, symbol)
        UnknownMethodError.new("#{error.message} (#{symbol})")
      end

      def method_index(methods, symbol, name)
        index = methods.index { |method| symbol_for_method(method) == symbol }
        raise UnknownMethodError, "tartan has no method #{symbol} in #{name}" unless index

        index
      end

      def fallback_verify(path:, source:, file:, declarations:, reason:, warning: nil)
        data = cli_file(path: path, source: source, file: file, declarations: declarations)
        Result.new(
          file: data[:name],
          exit_code: data[:exit_code],
          reports: build_cli_entries(data[:methods], data[:reports]),
          cutoffs: [],
          transport: :cli,
          warning: warning || fallback_warning(reason)
        )
      end

      def fallback_warning(error)
        "tartan server unavailable (#{error.message}); using CLI fallback"
      end

      # The CLI cannot check one method, so each fallback reads the whole file
      # once and serves every requested symbol from that result.
      def cli_file(path:, source:, file:, declarations:)
        key = [path, source, file, declarations]
        return @cli_file if @cli_file && @cli_file_key == key

        data = load_cli_file(path: path, source: source, file: file, declarations: declarations)
        @cli_file_key = key
        @cli_file = data
      end

      def load_cli_file(path:, source:, file:, declarations:)
        cli_path, cleanup = cli_input(path, source, file)
        methods = parse_ir(cli_path, declarations)
        reports = parse_verify(cli_path, declarations)
        {
          methods: methods,
          reports: reports,
          exit_code: @last_verify_code.to_i,
          name: file || path || cli_path
        }
      ensure
        cleanup&.call
      end

      def cli_input(path, source, file)
        return [path, nil] if path && source.nil?

        extension = File.extname(file || path || '.rb')
        extension = '.rb' if extension.empty?
        tempfile = Tempfile.new(['docscribe-tartan', extension])
        tempfile.write(source.to_s)
        tempfile.close
        [tempfile.path, -> { tempfile.unlink }]
      end

      def parse_ir(cli_path, declarations)
        args = ['ir', cli_path, '--format', 'json']
        args += ['--declarations', declarations] if declarations
        stdout, = run_cli(*args)
        parsed = JSON.parse(stdout)
        raise TransportError, 'tartan ir did not return a method array' unless parsed.is_a?(Array)

        parsed
      rescue JSON::ParserError
        raise TransportError, 'tartan ir returned invalid JSON'
      end

      def parse_verify(cli_path, declarations)
        args = ['verify', cli_path, '--format', 'json']
        args += ['--declarations', declarations] if declarations
        stdout, _stderr, code = run_cli(*args)
        @last_verify_code = code
        stdout.lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
      rescue JSON::ParserError
        raise TransportError, 'tartan verify returned invalid JSON'
      end

      def build_cli_entries(methods, reports)
        methods.each_with_index.filter_map do |method, index|
          cli_entry(method, index, reports)
        end
      end

      def cli_entry(method, index, reports)
        report = reports[index]
        return unless report

        {
          'symbol' => symbol_for_method(method),
          'report' => report,
          'types' => cli_types(method)
        }
      end

      # `tartan ir` reports one return type, so the fallback has no separate
      # inferred type to offer and uses the same value for both fields.
      def cli_types(method)
        {
          'params' => method['params'] || [],
          'return_type' => method['return_type'],
          'inferred_return_type' => method['return_type']
        }
      end

      def symbol_for_method(method)
        owner = method['owner']
        name = method['name'].to_s
        return name if owner.nil? || owner.to_s.empty?

        separator = method['class_method'] ? '.' : '#'
        "#{owner}#{separator}#{name}"
      end

      def run_cli(*args)
        Open3.popen3(@binary_path, *args) do |stdin, stdout, stderr, wait|
          stdin.close
          out_reader = Thread.new { stdout.read }
          err_reader = Thread.new { stderr.read }
          unless wait.join(@timeout_seconds)
            kill_process(wait.pid)
            raise TimeoutError, "tartan command timed out after #{@timeout_seconds}s"
          end
          [out_reader.value.to_s, err_reader.value.to_s, wait.value.exitstatus]
        end
      rescue Errno::ENOENT
        raise UnavailableError, "tartan binary not found: #{@binary_path}"
      end

      def kill_process(pid)
        Process.kill('TERM', pid)
        sleep 0.02
        Process.kill('KILL', pid)
        Process.waitpid(pid)
      rescue Errno::ECHILD, Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
