# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'shellwords'
require 'socket'
require 'tmpdir'

module ClientHelpers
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
