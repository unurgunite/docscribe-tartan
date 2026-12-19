# frozen_string_literal: true

module TypeFormatterHelpers
  def format(type)
    Docscribe::Tartan::TypeFormatter.format(type)
  end
end
