# frozen_string_literal: true

RSpec.describe Docscribe::Tartan do
  it 'has a version number' do
    expect(Docscribe::Tartan::VERSION).not_to be_nil
  end

  it 'requires docscribe at least 1.7.0' do
    expect(Docscribe::Tartan::MINIMUM_DOCSCRIBE_VERSION).to eq('1.7.0')
    expect(Gem::Version.new(Docscribe::VERSION)).to be >= Gem::Version.new('1.7.0')
  end

  it 'registers the collector plugin at priority 100 once' do
    Docscribe::Plugin::Registry.clear!
    expect(Docscribe::Tartan.register!).to be(true)
    expect(Docscribe::Tartan.register!).to be(false)
    entry = Docscribe::Plugin::Registry.collector_entries.find do |item|
      item.plugin.is_a?(Docscribe::Tartan::CollectorPlugin)
    end

    expect(entry).not_to be_nil
    expect(entry.priority).to eq(100)
  end
end
