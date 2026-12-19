# frozen_string_literal: true

RSpec.describe Docscribe::Tartan::Configuration do
  it 'uses the documented defaults' do
    config = described_class.new

    expect(config.enabled?).to be(true)
    expect(config.binary_path).to eq('tartan')
    expect(config.auto_start_server?).to be(true)
    expect(config.mode).to eq('fallback_and_verify')
    expect(config.emit_verified_tag?).to be(true)
    expect(config.verified_tag_name).to eq('note')
    expect(config.verified_tag_text).to eq('Verified by TARTAN (Lean 4)')
    expect(config.timeout_ms).to eq(5000)
    expect(config.method_scope).to eq('file')
    expect(config.workspace).to be_nil
  end

  it 'reads the tartan section of a docscribe config' do
    docscribe_config = Docscribe::Config.new('tartan' => {
                                               'enabled' => false,
                                               'mode' => 'fallback_only',
                                               'timeout_ms' => 1200
                                             })
    config = described_class.load(docscribe_config)

    expect(config.enabled?).to be(false)
    expect(config.mode).to eq('fallback_only')
    expect(config.timeout_ms).to eq(1200)
  end

  it 'falls back to defaults for an unknown mode or bad timeout' do
    config = described_class.new('mode' => 'strictest', 'timeout_ms' => 'soon')

    expect(config.mode).to eq('fallback_and_verify')
    expect(config.timeout_ms).to eq(5000)
  end

  it 'accepts documented method_scope and falls back for an unknown scope' do
    expect(described_class.new('method_scope' => 'documented').method_scope).to eq('documented')
    expect(described_class.new('method_scope' => 'everything').method_scope).to eq('file')
  end

  it 'reads a workspace path and treats an empty one as unset' do
    expect(described_class.new('workspace' => '/srv/tartan').workspace).to eq('/srv/tartan')
    expect(described_class.new('workspace' => '').workspace).to be_nil
  end

  it 'lets TARTAN_TIMEOUT_MS override the configured timeout' do
    previous = ENV['TARTAN_TIMEOUT_MS']
    ENV['TARTAN_TIMEOUT_MS'] = '2500'

    expect(described_class.new('timeout_ms' => 1200).timeout_ms).to eq(2500)
  ensure
    ENV['TARTAN_TIMEOUT_MS'] = previous
  end

  it 'ignores an invalid TARTAN_TIMEOUT_MS and keeps the configured timeout' do
    previous = ENV['TARTAN_TIMEOUT_MS']
    ENV['TARTAN_TIMEOUT_MS'] = 'soon'

    expect(described_class.new('timeout_ms' => 1200).timeout_ms).to eq(1200)
  ensure
    ENV['TARTAN_TIMEOUT_MS'] = previous
  end
end
