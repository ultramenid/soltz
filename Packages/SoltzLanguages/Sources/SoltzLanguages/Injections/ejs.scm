; The page, and the JavaScript in `<% %>`.
((content) @injection.content
 (#set! injection.language "html"))
((code) @injection.content
 (#set! injection.language "javascript"))
