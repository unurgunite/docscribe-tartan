# frozen_string_literal: true

require 'rubygems'
require 'docscribe/version'

require_relative 'tartan/version'

module Docscribe
  module Tartan
    MINIMUM_DOCSCRIBE_VERSION = '1.7.0'
    MINIMUM_TARTAN_VERSION = '0.1.16'
    TIMEOUT_ENV = 'TARTAN_TIMEOUT_MS'

    def self.env_timeout_ms
      value = Integer(ENV[TIMEOUT_ENV])
      value.positive? ? value : nil
    rescue ArgumentError, TypeError
      nil
    end
  end
end

if Gem::Version.new(Docscribe::VERSION) < Gem::Version.new(Docscribe::Tartan::MINIMUM_DOCSCRIBE_VERSION)
  raise LoadError,
        "docscribe-tartan requires docscribe >= #{Docscribe::Tartan::MINIMUM_DOCSCRIBE_VERSION}, " \
        "got #{Docscribe::VERSION}"
end

require 'docscribe/plugin'

require_relative 'tartan/error'
require_relative 'tartan/configuration'
require_relative 'tartan/type_formatter'
require_relative 'tartan/declarations'
require_relative 'tartan/result'
require_relative 'tartan/client'
require_relative 'tartan/method_walker'
require_relative 'tartan/plugin'
require_relative 'tartan/rbs'
require_relative 'tartan/rbs_cli'

module Docscribe
  module Tartan
    def self.register!(priority: CollectorPlugin::PRIORITY)
      existing = Docscribe::Plugin::Registry.collector_plugins.any? { |plugin| plugin.is_a?(CollectorPlugin) }
      return false if existing

      Docscribe::Plugin::Registry.register(CollectorPlugin.new, priority: priority)
      true
    end
  end
end

Docscribe::Tartan.register!
