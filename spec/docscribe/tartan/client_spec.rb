# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'shellwords'
require 'socket'
require 'tmpdir'

RSpec.describe Docscribe::Tartan::Client do
  def handle_connection(socket, handler)
    while (line = socket.gets)
      request = JSON.parse(line)
      response = handler.call(request)
      socket.write("#{JSON.generate(response)}\n") if response
    end
  rescue IOError, Errno::EPIPE
    nil
  ensure
    socket.close
  end

  def rpc_response(request, result)
    { 'jsonrpc' => '2.0', 'id' => request['id'], 'result' => result }
  end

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
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, auto_start_server: false)
      expect(client.ping).to eq({ 'version' => '0.1.14', 'protocol' => 1 })
    end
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

      expect(results.map(&:file)).to eq(%w[lib/a.rb lib/b.rb])
      expect(results.map(&:transport)).to eq(%i[socket socket])
    end
  end

  it 'falls back to the CLI when the daemon answers that the request timed out' do
    Dir.mktmpdir('tartan-timeout-spec') do |dir|
      binary, source = write_fake_cli(dir)
      path = File.join(dir, 'tartan.sock')
      server = UNIXServer.new(path)
      thread = Thread.new do
        socket = server.accept
        request = JSON.parse(socket.gets)
        socket.puts JSON.generate('jsonrpc' => '2.0', 'id' => request['id'],
                                  'error' => {
                                    'code' => -32_000,
                                    'message' => 'request timed out after 5000 ms'
                                  })
        socket.close
      rescue IOError, Errno::EPIPE
        nil
      end
      begin
        client = described_class.new(binary_path: binary, socket_path: path, auto_start_server: false)
        result = client.verify_file(path: source)

        expect(result.transport).to eq(:cli)
        expect(result.warning).to include('request timed out')
        expect(result.warning).to include('using CLI fallback')
      ensure
        server.close
        thread.kill
      end
    end
  end

  it 'raises a timeout when the server does not answer' do
    handler = lambda do |request|
      sleep 0.2
      rpc_response(request, {})
    end
    with_fake_handler(handler) do |path|
      client = described_class.new(socket_path: path, timeout_ms: 50, auto_start_server: false)

      expect { client.ping }.to raise_error(Docscribe::Tartan::TimeoutError)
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

  def with_fake_handler(handler)
    dir = Dir.mktmpdir('tartan-handler-spec')
    path = File.join(dir, 'tartan.sock')
    server = UNIXServer.new(path)
    thread = Thread.new do
      loop do
        socket = server.accept
        handle_connection(socket, handler)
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

  def cli_script(ir_path, verify_path)
    <<~SH
      #!/bin/sh
      case "$1" in
        ir) cat #{Shellwords.escape(ir_path)} ;;
        verify) cat #{Shellwords.escape(verify_path)} ;;
      esac
    SH
  end

  def write_fake_cli(dir)
    ir_path = File.join(dir, 'ir.json')
    verify_path = File.join(dir, 'verify.ndjson')
    binary = File.join(dir, 'tartan')
    source = File.join(dir, 'sample file.rb')
    File.write(ir_path, JSON.generate(fake_ir_methods))
    File.write(verify_path, "#{fake_verify_line}\n")
    File.write(binary, cli_script(ir_path, verify_path))
    File.chmod(0o755, binary)
    File.write(source, "class Calc\n  def build; end\nend\n")
    [binary, source]
  end
end
