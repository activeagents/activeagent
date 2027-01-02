# Schema generator: nested association definitions

Branch: `fix/c18175-nested-association-defs`

## What changed

`to_json_schema(include_associations: true, nested_associations: true)` on an
ActiveRecord model puts each associated model's object schema under `$defs`.
It used to put the wrapper `to_json_schema` returns there (`name`, `schema`,
`strict`), which a `$ref` cannot use.

## What was tested

`test/schema_generator_test.rb`: has_many, has_one, belongs_to, strict mode,
and the schema the mock provider receives. No live request was made.

## Still open

`include_associations: true` without `nested_associations: true` still emits
`$ref`s with no matching definition.
