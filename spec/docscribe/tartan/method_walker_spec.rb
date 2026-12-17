# frozen_string_literal: true

RSpec.describe Docscribe::Tartan::MethodWalker do
  def methods_for(source)
    buffer = Parser::Source::Buffer.new('lib/sample.rb', source: source)
    ast = Docscribe::Parsing.parse_buffer(buffer)
    described_class.collect(ast)
  end

  it 'builds symbols for instance, class, nested and top-level methods' do
    source = <<~RUBY
      def top_level
        1
      end

      module Outer
        class Calc
          def add(a, b = 1)
            a + b
          end

          def self.flag(x)
            x
          end

          class << self
            def reset
              nil
            end
          end
        end
      end
    RUBY

    methods = methods_for(source)

    expect(methods.map(&:symbol)).to eq(
      ['top_level', 'Outer::Calc#add', 'Outer::Calc.flag', 'Outer::Calc.reset']
    )
    expect(methods.find { |method| method.symbol == 'Outer::Calc#add' }.param_names).to eq(%w[a b])
  end

  it 'anchors a Sorbet method override on its sig block' do
    source = <<~RUBY
      class Calc
        sig { returns(Integer) }
        def value
          1
        end
      end
    RUBY

    method = methods_for(source).first

    expect(method.symbol).to eq('Calc#value')
    expect(method.anchor_node.type).to eq(:block)
    expect(method.anchor_node.loc.line).to eq(2)
  end
end
