--- Shared operator vocabulary: lexer recognition and Pratt binding powers.
return {
  ["||"] = 1,
  ["&&"] = 2,
  ["=="] = 3,
  ["!="] = 3,
  ["<"] = 3,
  [">"] = 3,
  ["<="] = 3,
  [">="] = 3,
  ["+"] = 4,
  ["-"] = 4,
  ["*"] = 5,
  ["/"] = 5,
  ["%"] = 5,
}
