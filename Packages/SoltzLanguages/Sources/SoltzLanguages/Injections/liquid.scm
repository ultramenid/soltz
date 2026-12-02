; The page, and what Shopify's sections hold in `{% schema %}`, `{% style %}`, `{% stylesheet %}` and `{% javascript %}`.
((template_content) @injection.content
 (#set! injection.language "html"))
((json_content) @injection.content
 (#set! injection.language "json"))
((style_content) @injection.content
 (#set! injection.language "css"))
((stylesheet_content) @injection.content
 (#set! injection.language "css"))
((js_content) @injection.content
 (#set! injection.language "javascript"))
((front_matter) @injection.content
 (#set! injection.language "yaml"))
