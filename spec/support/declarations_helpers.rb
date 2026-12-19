# frozen_string_literal: true

module DeclarationsHelpers
  def document(methods, version: 1)
    { 'schema_version' => version, 'source' => 'rbs', 'source_version' => '1.0', 'methods' => methods }
  end

  def signature(owner: 'Calc', method: 'build', class_method: false, return_type: 'String',
                params: [{ 'name' => 'name', 'type' => 'String' }])
    {
      'owner' => owner, 'method' => method, 'class_method' => class_method,
      'params' => params, 'return_type' => return_type
    }
  end

  def methods_of(source)
    ast = Docscribe::Parsing.parse(source)
    Docscribe::Tartan::MethodWalker.collect(ast)
  end
end
