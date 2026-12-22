(string) @json.string
(pair key: (string) @json.key)
(number) @json.number
[(true) (false)] @json.boolean
(null) @json.null
(escape_sequence) @json.escape
(comment) @comment
["{" "["] @json.open
["}" "]"] @json.close
["," ":"] @json.separator
