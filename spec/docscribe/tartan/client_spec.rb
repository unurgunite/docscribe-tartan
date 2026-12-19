# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'shellwords'
require 'socket'
require 'tmpdir'

RSpec.describe Docscribe::Tartan::Client do
  def raw_result(file: 'lib/sample.rb', verdict: 'proven')
    {
      'file' => file,
      'exit_code' => 0,
      'reports' => [
        {
          'symbol' => 'Calc#build',
          'report' => { 'version' => 2, 'verdict' => verdict, 'diagnostics' => [], 'hypotheses' => [] }
        }
      ],
      'cutoffs' => []
    }
  end

  it 'answers ping over a unix socket' do
    handler = lambda do |request|
      expect(request['method']).to eq('ping')
      rpc_response(request, { 'version' => '0.1.14', 'protocol' => 1 })
    end
    with_fake_handler(handler, auto_ping: false) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      expect(client.ping).to eq({ 'version' => '0.1.14', 'protocol' => 1 })
    end
  end

  it 'uses TARTAN_TIMEOUT_MS over the constructor timeout' do
    previous = ENV['TARTAN_TIMEOUT_MS']
    ENV['TARTAN_TIMEOUT_MS'] = '2500'
    client = described_class.new(socket_path: '/tmp/tartan-timeout-env.sock', timeout_ms: 100,
                                 auto_start_server: false)

    expect(client.timeout_ms).to eq(2500)
  ensure
    ENV['TARTAN_TIMEOUT_MS'] = previous
  end

  it 'sends source text and returns the daemon result' do
    captured = nil
    handler = lambda do |request|
      captured = request
      rpc_response(request, raw_result)
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      result = client.verify_source('def build; end', file: 'lib/sample.rb')

      expect(captured['method']).to eq('verify')
      expected_params = {
        'source' => 'def build; end',
        'language' => 'ruby',
        'file' => 'lib/sample.rb',
        'timeout_ms' => 5000
      }
      expect(captured['params']).to eq(expected_params)
      expect(result.transport).to eq(:socket)
      expect(result.warning).to be_nil
      expect(result.exit_code).to eq(0)
      expect(result.reports.first['symbol']).to eq('Calc#build')
    end
  end

  it 'sends a batch array in one connection and keeps request order' do
    handler = lambda do |requests|
      expect(requests).to be_an(Array)
      requests.map do |request|
        rpc_response(request, raw_result(file: request['params']['path']))
      end
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      results = client.check_batch(%w[lib/a.rb lib/b.rb])

      expect(results.map(&:file)).to eq(%w[lib/a.rb lib/b.rb].map { |path| File.expand_path(path) })
      expect(results.map(&:transport)).to eq(%i[socket socket])
    end
  end

  it 'starts an auto-started daemon in the configured workspace' do
    Dir.mktmpdir('tartan-workspace-spec') do |dir|
      workspace = File.join(dir, 'checkout')
      FileUtils.mkdir_p(workspace)
      binary = File.join(dir, 'tartan')
      log = File.join(dir, 'pwd')
      File.write(binary, "#!/bin/sh\n/bin/pwd > #{Shellwords.escape(log)}\n")
      File.chmod(0o755, binary)

      client = described_class.new(binary_path: binary, socket_path: File.join(Dir.tmpdir, 'tartan-workspace.sock'),
                                   timeout_ms: 5000, workspace: workspace)
      expect { client.ping }.to raise_error(Docscribe::Tartan::DaemonUnavailable)
      expect(File.realpath(File.read(log).strip)).to eq(File.realpath(workspace))
    end
  end

  it 'uses the checkout around a local binary as the workspace' do
    Dir.mktmpdir('tartan-inferred-workspace-spec') do |dir|
      checkout = File.join(dir, 'checkout')
      FileUtils.mkdir_p(File.join(checkout, 'bin'))
      FileUtils.mkdir_p(File.join(checkout, 'lean'))
      File.write(File.join(checkout, 'lean', 'lakefile.lean'), '')
      binary = File.join(checkout, 'bin', 'tartan')
      log = File.join(dir, 'pwd')
      File.write(binary, "#!/bin/sh\n/bin/pwd > #{Shellwords.escape(log)}\n")
      File.chmod(0o755, binary)

      client = described_class.new(binary_path: binary, socket_path: File.join(Dir.tmpdir, 'tartan-workspace.sock'),
                                   timeout_ms: 5000)
      expect { client.ping }.to raise_error(Docscribe::Tartan::DaemonUnavailable)
      expect(File.realpath(File.read(log).strip)).to eq(File.realpath(checkout))
    end
  end

  it 'reports a workspace that does not exist' do
    client = described_class.new(binary_path: '/bin/sh', socket_path: File.join(Dir.tmpdir, 'tartan-missing.sock'),
                                 workspace: '/nonexistent/tartan', timeout_ms: 100)

    expect { client.ping }
      .to raise_error(Docscribe::Tartan::UnavailableError, /workspace not found/)
  end

  it 'falls back to the CLI when the daemon answers that the request timed out' do
    Dir.mktmpdir('tartan-timeout-spec') do |dir|
      binary, source = write_fake_cli(dir)
      handler = lambda do |request|
        { 'jsonrpc' => '2.0', 'id' => request['id'],
          'error' => { 'code' => -32_000, 'message' => 'request timed out after 5000 ms' } }
      end
      with_fake_handler(handler) do |path|
        client = described_class.new(binary_path: binary, socket_path: path, auto_start_server: false)
        result = client.verify_file(path: source)

        expect(result.transport).to eq(:cli)
        expect(result.warning).to include('request timed out')
        expect(result.warning).to include('using CLI fallback')
      end
    end
  end

  it 'raises a timeout when the server does not answer' do
    handler = lambda do |request|
      sleep 0.2
      rpc_response(request, {})
    end
    with_fake_handler(handler, auto_ping: false) do |path|
      client = described_class.new(socket_path: path, timeout_ms: 50, auto_start_server: false)

      expect { client.ping }.to raise_error(Docscribe::Tartan::TimeoutError)
    end
  end

  it 'refuses a TARTAN older than the minimum version' do
    handler = ->(request) { rpc_response(request, raw_result) }
    with_fake_handler(handler, version: '0.1.12') do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)

      expect { client.verify_source('def build; end', file: 'lib/sample.rb') }
        .to raise_error(Docscribe::Tartan::UnavailableError,
                        /tartan >= 0\.1\.16 is required, got 0\.1\.12/)
    end
  end

  it 'refuses an old TARTAN CLI version in the fallback' do
    Dir.mktmpdir('tartan-old-cli-spec') do |dir|
      binary, source = write_fake_cli(dir, version: '0.1.12')
      client = described_class.new(
        binary_path: binary,
        socket_path: File.join(Dir.tmpdir, 'tartan-missing.sock'),
        auto_start_server: false
      )

      expect { client.verify_file(path: source) }
        .to raise_error(Docscribe::Tartan::UnavailableError,
                        /tartan >= 0\.1\.16 is required, got 0\.1\.12/)
    end
  end

  it 'falls back to the CLI when the daemon is unavailable' do
    Dir.mktmpdir('tartan-cli-spec') do |dir|
      binary, source = write_fake_cli(dir)
      client = described_class.new(
        binary_path: binary,
        socket_path: File.join(dir, 'missing.sock'),
        auto_start_server: false
      )
      result = client.verify_file(path: source)

      expect(result.transport).to eq(:cli)
      expect(result.warning).to include('using CLI fallback')
      expect(result.reports.first['symbol']).to eq('Calc#build')
      expect(result.reports.first.dig('types', 'inferred_return_type', 'kind')).to eq('nominal')
    end
  end

  it 'raises UnavailableError when neither the socket nor the binary exists' do
    client = described_class.new(
      binary_path: '/nonexistent/tartan',
      socket_path: '/nonexistent/tartan.sock',
      auto_start_server: false
    )

    expect { client.verify_source('def foo; end') }
      .to raise_error(Docscribe::Tartan::UnavailableError, /tartan binary not found/)
  end

  it 'checks one method over the socket and returns its single report' do
    captured = nil
    handler = lambda do |request|
      captured = request
      rpc_response(request, raw_result)
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      result = client.verify_method(symbol: 'Calc#build', source: 'def build; end', file: 'lib/sample.rb')

      expect(captured['method']).to eq('verify_method')
      expect(captured['params']).to include(
        'symbol' => 'Calc#build',
        'source' => 'def build; end',
        'file' => 'lib/sample.rb',
        'timeout_ms' => 5000
      )
      expect(result.reports.map { |report| report['symbol'] }).to eq(['Calc#build'])
      expect(result.transport).to eq(:socket)
    end
  end

  it 'asks the daemon for one method types without a verdict' do
    captured = nil
    types = { 'params' => [], 'return_type' => { 'kind' => 'int' }, 'inferred_return_type' => { 'kind' => 'int' } }
    handler = lambda do |request|
      captured = request
      rpc_response(request, { 'file' => 'lib/sample.rb', 'symbol' => 'Calc#build', 'types' => types })
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      result = client.infer_method(symbol: 'Calc#build', source: 'def build; end', file: 'lib/sample.rb')

      expect(captured['method']).to eq('infer_method')
      expect(captured['params']).to include('symbol' => 'Calc#build', 'timeout_ms' => 5000)
      expect(result.symbol).to eq('Calc#build')
      expect(result.types['return_type']).to eq({ 'kind' => 'int' })
      expect(result.transport).to eq(:socket)
    end
  end

  it 'raises UnknownMethodError when the daemon reports an unknown symbol' do
    handler = lambda do |request|
      {
        'jsonrpc' => '2.0',
        'id' => request['id'],
        'error' => { 'code' => -32_602, 'message' => 'no method Calc#nope in lib/sample.rb' }
      }
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)

      expect { client.verify_method(symbol: 'Calc#nope', source: 'def build; end') }
        .to raise_error(Docscribe::Tartan::UnknownMethodError, /no method Calc#nope/)
      expect { client.infer_method(symbol: 'Calc#nope', source: 'def build; end') }
        .to raise_error(Docscribe::Tartan::UnknownMethodError, /no method Calc#nope/)
    end
  end

  it 'filters the CLI fallback to the requested method for verify_method' do
    Dir.mktmpdir('tartan-method-cli-spec') do |dir|
      binary, source = write_fake_cli(dir)
      client = described_class.new(
        binary_path: binary,
        socket_path: File.join(Dir.tmpdir, 'tartan-missing.sock'),
        auto_start_server: false
      )
      result = client.verify_method(symbol: 'Calc#build', path: source)

      expect(result.transport).to eq(:cli)
      expect(result.warning).to include('using CLI fallback')
      expect(result.reports.map { |report| report['symbol'] }).to eq(['Calc#build'])
      expect(result.reports.first.dig('types', 'return_type', 'name')).to eq('Array')
    end
  end

  it 'runs the CLI fallback once per file for repeated method requests' do
    Dir.mktmpdir('tartan-method-cache-spec') do |dir|
      binary, source = write_counting_cli(dir)
      client = described_class.new(
        binary_path: binary,
        socket_path: File.join(Dir.tmpdir, 'tartan-missing.sock'),
        auto_start_server: false
      )
      first = client.verify_method(symbol: 'Calc#build', path: source)
      second = client.verify_method(symbol: 'Calc#total', path: source)

      expect([first.reports.first['symbol'], second.reports.first['symbol']]).to eq(%w[Calc#build Calc#total])
      expect(File.readlines(File.join(dir, 'cli.log'), chomp: true)).to eq(%w[--version ir verify])
    end
  end

  it 'answers infer_method from the CLI IR and rejects an unknown symbol' do
    Dir.mktmpdir('tartan-infer-cli-spec') do |dir|
      binary, source = write_fake_cli(dir)
      client = described_class.new(
        binary_path: binary,
        socket_path: File.join(Dir.tmpdir, 'tartan-missing.sock'),
        auto_start_server: false
      )
      result = client.infer_method(symbol: 'Calc#build', path: source)

      expect(result.transport).to eq(:cli)
      expect(result.symbol).to eq('Calc#build')
      expect(result.types['inferred_return_type']['kind']).to eq('nominal')
      expect { client.verify_method(symbol: 'Calc#nope', path: source) }
        .to raise_error(Docscribe::Tartan::UnknownMethodError, /no method Calc#nope/)
      expect { client.infer_method(symbol: 'Calc#nope', path: source) }
        .to raise_error(Docscribe::Tartan::UnknownMethodError, /no method Calc#nope/)
    end
  end

  def with_fake_handler(handler, auto_ping: true, version: '0.1.16')
    dir = Dir.mktmpdir('tartan-handler-spec')
    path = File.join(dir, 'tartan.sock')
    server = UNIXServer.new(path)
    thread = Thread.new do
      loop do
        socket = server.accept
        handle_connection(socket, handler, auto_ping, version)
      end
    rescue IOError, Errno::EBADF
      nil
    end
    yield path
  ensure
    server&.close
    thread&.kill
    FileUtils.rm_rf(dir)
  end

  def handle_connection(socket, handler, auto_ping, version)
    while (line = socket.gets)
      request = JSON.parse(line)
      response = if auto_ping && request.is_a?(Hash) && request['method'] == 'ping'
                   rpc_response(request, { 'version' => version, 'protocol' => 1 })
                 else
                   handler.call(request)
                 end
      socket.write("#{JSON.generate(response)}\n") if response
    end
  rescue IOError, Errno::EPIPE
    nil
  ensure
    socket.close
  end

  def write_counting_cli(dir)
    ir_path = File.join(dir, 'ir.json')
    verify_path = File.join(dir, 'verify.ndjson')
    log_path = File.join(dir, 'cli.log')
    binary = File.join(dir, 'tartan')
    source = File.join(dir, 'sample file.rb')
    methods = fake_ir_methods + [
      { 'name' => 'total', 'owner' => 'Calc', 'class_method' => false, 'params' => [],
        'return_type' => { 'kind' => 'int' } }
    ]
    File.write(ir_path, JSON.generate(methods))
    File.write(verify_path, "#{fake_verify_line}\n#{fake_verify_line}\n")
    File.write(binary, <<~SH)
      #!/bin/sh
      echo "$1" >> #{Shellwords.escape(log_path)}
      case "$1" in
        --version) echo "tartan 0.1.16" ;;
        ir) cat #{Shellwords.escape(ir_path)} ;;
        verify) cat #{Shellwords.escape(verify_path)} ;;
      esac
    SH
    File.chmod(0o755, binary)
    File.write(source, "class Calc\n  def build; end\n  def total; end\nend\n")
    [binary, source]
  end

  def write_fake_cli(dir, version: '0.1.16')
    ir_path = File.join(dir, 'ir.json')
    verify_path = File.join(dir, 'verify.ndjson')
    binary = File.join(dir, 'tartan')
    source = File.join(dir, 'sample file.rb')
    File.write(ir_path, JSON.generate(fake_ir_methods))
    File.write(verify_path, "#{fake_verify_line}\n")
    File.write(binary, cli_script(ir_path, verify_path, version))
    File.chmod(0o755, binary)
    File.write(source, "class Calc\n  def build; end\nend\n")
    [binary, source]
  end

  def fake_ir_methods
    [
      {
        'name' => 'build',
        'owner' => 'Calc',
        'class_method' => false,
        'params' => [],
        'return_type' => {
          'kind' => 'nominal', 'name' => 'Array',
          'args' => [{ 'kind' => 'string' }]
        }
      }
    ]
  end

  def fake_verify_line
    JSON.generate('version' => 2, 'verdict' => 'proven', 'diagnostics' => [], 'hypotheses' => [])
  end

  def cli_script(ir_path, verify_path, version = '0.1.16')
    <<~SH
      #!/bin/sh
      case "$1" in
        --version) echo "tartan #{version}" ;;
        ir) cat #{Shellwords.escape(ir_path)} ;;
        verify) cat #{Shellwords.escape(verify_path)} ;;
      esac
    SH
  end

  def rpc_response(request, result)
    { 'jsonrpc' => '2.0', 'id' => request['id'], 'result' => result }
  end
end
