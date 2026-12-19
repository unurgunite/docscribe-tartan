# frozen_string_literal: true

require_relative 'lib/docscribe/tartan/version'

Gem::Specification.new do |spec|
  spec.name = 'docscribe-tartan'
  spec.version = Docscribe::Tartan::VERSION
  spec.authors = ['unurgunite']

  spec.summary = 'TARTAN verification plugin for Docscribe.'
  spec.description = <<~DESCRIPTION.strip
    Docscribe collector plugin that verifies Ruby sources through the TARTAN
    JSON-RPC daemon over a Unix socket, falls back to the tartan CLI when
    unavailable, and returns structured type annotations.
  DESCRIPTION
  spec.homepage = 'https://github.com/unurgunite/docscribe-tartan'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 2.7.0'
  spec.metadata['homepage_uri'] = spec.homepage
  spec.metadata['source_code_uri'] = 'https://github.com/unurgunite/docscribe-tartan'
  spec.metadata['changelog_uri'] = 'https://github.com/unurgunite/docscribe-tartan/blob/master/CHANGELOG.md'

  # Uncomment the line below to require MFA for gem pushes.
  # This helps protect your gem from supply chain attacks by ensuring
  # no one can publish a new version without multi-factor authentication.
  # See: https://guides.rubygems.org/mfa-requirement-opt-in/
  spec.metadata['rubygems_mfa_required'] = 'true'

  # Specify which files should be added to the gem when it is released.
  # The `git ls-files -z` loads the files in the RubyGem that have been added into git.
  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[assets/ bin/ Gemfile .gitignore .rspec .github/ spec/ .rubocop.yml]) ||
        %w[CODE_OF_CONDUCT.md CONTRIBUTING.md SECURITY.md].include?(f)
    end
  end
  spec.bindir = 'exe'
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ['lib']

  spec.add_dependency 'docscribe', '>= 1.7.0'

  # For more information and examples about making a new gem, check out our
  # guide at: https://guides.rubygems.org/make-your-own-gem/
end
