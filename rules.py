# Adapted from OpenSkydive safety.rs
import re
DENY_TEXT_RE = re.compile('(?i)(remove-item\\b[^\\n]*-(recurse|r)\\b[^\\n]*-(force|f)\\b|remove-item\\b[^\\n]*-(force|f)\\b[^\\n]*-(recurse|r)\\b|\\brd\\s+/s|\\brmdir\\s+/s|\\bdel\\s+/[a-z]*s|\\bformat\\s+[a-z]:|\\bdiskpart\\b|\\bclear-disk\\b|\\breg\\s+delete\\b|\\bbcdedit\\b|\\bshutdown\\s+/[sr]|\\bstop-computer\\b|\\brestart-computer\\b|(irm|iwr|invoke-webrequest|invoke-restmethod|curl|wget)[^|\\n]*\\|\\s*(iex|invoke-expression|sh|bash|powershell)|powershell\\b[^\\n]*-enc|\\brm\\s+-[a-z]*r[a-z]*f|\\brm\\s+-[a-z]*f[a-z]*r|\\bsudo\\b|\\bmkfs\\b|\\bcipher\\s+/w)')
RISKY_WORDS_RE = re.compile('(?i)\\b(send|delete|remove|erase|trash|recycle\\s+bin|buy|purchase|pay|payment|checkout|order|transfer|wire|publish|post|tweet|submit|unsubscribe|uninstall|reset|sign\\s*out|log\\s*out|permanently|drop\\s+table)\\b')
MILD_WORDS_RE = re.compile('(?i)\\b(save|download|install|accept|allow|share|invite|reply|forward|close|quit)\\b')
