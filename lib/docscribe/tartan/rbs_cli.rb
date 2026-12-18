# frozen_string_literal: true

require 'fileutils'
require 'optparse'
require 'yaml'

module Docscribe
  module Tartan
    module Rbs
      # `docscribe-tartan-rbs [options] [files...]` writes Lean-verified RBS
      # files from the same source Docscribe reads.
      class CLI
        BANNER = 'Usage: docscribe-tartan-rbs [options] [files...]'

        def initialize(client: nil, out: $stdout, err: $stderr)
          @client = client
          @out = out
          @err = err
        end

        def run(argv)
          options = parse_options(argv)
          paths = expand_paths(argv)
          return no_files if paths.empty?

          run_with(options, paths)
        end

        private

        def parse_options(argv)
          options = { output_dir: 'sig', dry_run: false, force: false, config: nil }
          OptionParser.new(BANNER) do |opts|
            opts.on('-o', '--output DIR', 'Output directory (default: sig)') { |dir| options[:output_dir] = dir }
            opts.on('-n', '--dry-run', 'Print generated RBS to stdout') { options[:dry_run] = true }
            opts.on('-f', '--force', 'Overwrite existing files') { options[:force] = true }
            opts.on('-c', '--config PATH', 'docscribe.yml path') { |path| options[:config] = path }
            opts.on('-h', '--help', 'Show this help') do
              @out.puts opts
              exit 0
            end
          end.parse!(argv)
          options
        end

        def expand_paths(args)
          files = []
          args = ['.'] if args.empty?
          args.each do |path|
            if File.directory?(path)
              files.concat(Dir.glob(File.join(path, '**', '*.rb')))
            elsif File.file?(path)
              files << path
            else
              @err.puts "Skipping missing path: #{path}"
            end
          end
          files.uniq.sort
        end

        def no_files
          @err.puts 'No files found. Pass files or directories (e.g. `docscribe-tartan-rbs lib`).'
          2
        end

        def run_with(options, paths)
          errors = 0
          config = configuration(options[:config])
          paths.each do |path|
            generate_for_file(path, options, config) or (errors += 1)
          end
          errors.zero? ? 0 : 1
        end

        def configuration(path)
          return Configuration.load unless path

          Configuration.load(YAML.load_file(path))
        end

        def generate_for_file(path, options, config)
          source = File.read(path)
          content = Rbs.generate(source: source, path: path, config: config, client: @client)
          output_rbs(content, path, options)
          true
        rescue Error, StandardError => e
          @err.puts "Error processing #{path}: #{e.class}: #{e.message}"
          false
        end

        def output_rbs(content, path, options)
          if options[:dry_run]
            @out.puts content
            return true
          end

          out_path = rbs_output_path(path, options[:output_dir])
          if File.exist?(out_path) && !options[:force]
            @err.puts "Skipping #{out_path} (use --force to overwrite)"
            return true
          end
          FileUtils.mkdir_p(File.dirname(out_path))
          File.write(out_path, content)
          @out.puts "Generated #{out_path}"
          true
        end

        def rbs_output_path(source_path, output_dir)
          absolute = File.expand_path(source_path)
          pwd = File.expand_path(Dir.pwd)
          relative = absolute.start_with?("#{pwd}/") ? absolute.sub("#{pwd}/", '') : File.basename(absolute)
          File.join(output_dir, relative.sub(/\.rb\z/, '.rbs'))
        end
      end
    end
  end
end
