; Its code, attribute values and `script.` blocks are JavaScript.
([(javascript) (quoted_javascript)] @injection.content
 (#set! injection.language "javascript"))
((script_block) @injection.content
 (#set! injection.language "javascript"))
