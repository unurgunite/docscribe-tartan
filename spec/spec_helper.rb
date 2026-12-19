# frozen_string_literal: true

require 'docscribe'
require 'docscribe/tartan'

Dir[File.join(__dir__, 'support', '*.rb')].sort.each { |file| require file }

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  config.after { Docscribe::Plugin::Registry.clear! }
end
