# Schema generator: range and dynamic validations

Branch: `fix/c18176-inclusion-range-schema`

## What changed

`SchemaGenerator` copied validation options into the schema unchanged. Rails
also accepts a Range, a Proc or a Symbol for them, and `within:` for `in:`.

- A numeric Range on `inclusion` or `numericality` sets the numeric limits.
- `inclusion: { within: ... }` is read like `in:`.
- A stepped Range, such as `(5..25).step(5)`, still becomes an `enum`. An
  endless one adds no constraint.
- `BigDecimal` and `Rational` values become Floats, because both serialize to
  JSON as strings.
- A Proc, a Symbol, an infinite limit, and a Range of dates or strings add no
  constraint.

## What was tested

`test/schema_generator_test.rb`, on the JSON of the generated property. No live
request was made.

## Still open

Both were already so before this change, and are left as they were:

- `to_json_schema` returns snake_case keywords (`exclusive_maximum`,
  `min_length`). `response_format` converts them to camelCase. A schema used
  elsewhere keeps them as they are.
- `format` copies the source of a Ruby Regexp into `pattern`. Ruby anchors such
  as `\A` and `\z` are not part of the ECMA-262 syntax JSON Schema recommends,
  and flags such as `/i` are lost.
