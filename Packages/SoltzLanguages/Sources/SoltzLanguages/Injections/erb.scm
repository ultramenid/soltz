; The page, and the Ruby in `<% %>`.
((content) @injection.content
 (#set! injection.language "html"))
((code) @injection.content
 (#set! injection.language "ruby"))
