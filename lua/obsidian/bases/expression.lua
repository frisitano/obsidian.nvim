--- Public expression API. User text is tokenized and interpreted, never compiled.
local parser = require "obsidian.bases.expression.parser"
local evaluator = require "obsidian.bases.expression.evaluator"
local errors = require "obsidian.bases.expression.errors"
local values = require "obsidian.bases.functions"

return {
  parse = parser.parse,
  evaluate = evaluator.evaluate,
  field = evaluator.field,
  truth = values.truth,
  fail = errors.fail,
}
