; A fence is the language it names (`ts`, `shell`: `CodeLanguage.named`), HTML is HTML, front matter YAML or TOML.
(fenced_code_block
 (info_string (language) @injection.language)
 (code_fence_content) @injection.content)
((html_block) @injection.content
 (#set! injection.language "html"))
((minus_metadata) @injection.content
 (#set! injection.language "yaml"))
((plus_metadata) @injection.content
 (#set! injection.language "toml"))
