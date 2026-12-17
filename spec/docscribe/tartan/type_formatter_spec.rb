# frozen_string_literal: true

RSpec.describe Docscribe::Tartan::TypeFormatter do
  def format(type)
    described_class.format(type)
  end

  it 'renders primitive types as YARD names' do
    expect(format('kind' => 'int')).to eq('Integer')
    expect(format('kind' => 'string')).to eq('String')
    expect(format('kind' => 'bool')).to eq('Boolean')
    expect(format('kind' => 'nil')).to eq('nil')
    expect(format('kind' => 'top')).to eq('Object')
  end

  it 'renders a nominal collection with its element type' do
    type = { 'kind' => 'nominal', 'name' => 'Array', 'args' => [{ 'kind' => 'string' }] }

    expect(format(type)).to eq('Array<String>')
  end

  it 'uses commas at the top level and pipes inside a generic argument' do
    union = {
      'kind' => 'union',
      'members' => [{ 'kind' => 'string' }, { 'kind' => 'nil' }]
    }
    array = { 'kind' => 'nominal', 'name' => 'Array', 'args' => [union] }

    expect(format(union)).to eq('String, nil')
    expect(format(array)).to eq('Array<String | nil>')
  end

  it 'renders a hash with two type arguments' do
    type = {
      'kind' => 'nominal', 'name' => 'Hash',
      'args' => [{ 'kind' => 'symbol' }, { 'kind' => 'int' }]
    }

    expect(format(type)).to eq('Hash<Symbol, Integer>')
  end

  it 'renders tuples and intersections' do
    tuple = { 'kind' => 'tuple', 'elems' => [{ 'kind' => 'int' }, { 'kind' => 'string' }] }
    intersection = { 'kind' => 'inter', 'members' => [{ 'kind' => 'int' }, { 'kind' => 'string' }] }

    expect(format(tuple)).to eq('(Integer, String)')
    expect(format(intersection)).to eq('Integer & String')
  end
end
