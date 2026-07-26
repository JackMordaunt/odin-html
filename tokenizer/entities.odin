#+feature dynamic-literals

package tokenizer

NAMED_ENTITIES := map[string]string {
    "amp"    = "&",
    "lt"     = "<",
    "gt"     = ">",
    "quot"   = "\"",
    "apos"   = "'",
    "nbsp"   = "\u00a0",
    "copy"   = "\u00a9",
    "reg"    = "\u00ae",
    "trade"  = "\u2122",
    "hellip" = "\u2026",
    "mdash"  = "\u2014",
    "ndash"  = "\u2013",
    "lsquo"  = "\u2018",
    "rsquo"  = "\u2019",
    "ldquo"  = "\u201c",
    "rdquo"  = "\u201d",
    "laquo"  = "\u00ab",
    "raquo"  = "\u00bb",
    "deg"    = "\u00b0",
    "plusmn" = "\u00b1",
    "times"  = "\u00d7",
    "divide" = "\u00f7",
    "euro"   = "\u20ac",
    "pound"  = "\u00a3",
    "cent"   = "\u00a2",
    "yen"    = "\u00a5",
    "sect"   = "\u00a7",
    "para"   = "\u00b6",
    "middot" = "\u00b7",
    "bull"   = "\u2022",
    "dagger" = "\u2020",
    "Dagger" = "\u2021",
    "permil" = "\u2030",
    "prime"  = "\u2032",
    "Prime"  = "\u2033",
    "infin"  = "\u221e",
    "ne"     = "\u2260",
    "le"     = "\u2264",
    "ge"     = "\u2265",
    "minus"  = "\u2212",
    "lowast" = "\u2217",
    "radic"  = "\u221a",
    "sum"    = "\u2211",
    "int"    = "\u222b",
    "asymp"  = "\u2248",
    "equiv"  = "\u2261",
    "larr"   = "\u2190",
    "uarr"   = "\u2191",
    "rarr"   = "\u2192",
    "darr"   = "\u2193",
    "harr"   = "\u2194",
}

lookup_named_entity :: proc(name: string) -> (replacement: string, ok: bool) {
    if name in NAMED_ENTITIES {
        replacement = NAMED_ENTITIES[name]
        ok = true
    }
    return
}
