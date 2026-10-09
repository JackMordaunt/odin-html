// lexbor_dump — print a document's html5lib `| `-prefixed tree serialization
// using lexbor as the oracle.
//
// lexbor passes essentially the whole html5lib suite, so a difference between
// its output and cmd/treedump's is (almost always) a bug here rather than
// there. scripts/difftest.py drives both over a corpus of real pages and
// minimizes whatever diverges.
//
// Serialization matches the format documented in
// html/syntax/parsing/resources/README.md upstream: two-space indent per depth
// under a "| " prefix, each attribute on its own line one level deeper (sorted
// by name), text raw in double quotes, template contents as "content".
//
// Build (see scripts/difftest.py, which does this automatically):
//   cc -O2 -o build/lexbor_dump scripts/oracle/lexbor_dump.c \
//      -I/opt/homebrew/include -L/opt/homebrew/lib -llexbor
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <lexbor/html/html.h>
#include <lexbor/dom/interfaces/comment.h>
#include <lexbor/dom/interfaces/document_type.h>

static void print_indent(int depth) {
    fputs("| ", stdout);
    for (int i = 0; i < depth; i++) fputs("  ", stdout);
}

static void print_raw(const lxb_char_t *data, size_t len) {
    fwrite(data, 1, len, stdout);
}

typedef struct {
    const lxb_char_t *name;
    size_t            name_len;
    const lxb_char_t *value;
    size_t            value_len;
    const char       *prefix;     /* "xlink"/"xml"/"xmlns" for adjusted foreign attributes, else NULL */
} attr_t;

/* The printed form of an attribute name: "prefix local" for an adjusted
 * foreign attribute, the literal name otherwise. html5lib sorts by it. */
static size_t printed_name(const attr_t *a, char *out, size_t cap) {
    const lxb_char_t *local = a->name;
    size_t local_len = a->name_len;
    if (a->prefix != NULL) {
        for (size_t k = 0; k < a->name_len; k++) {
            if (a->name[k] == ':') { local = a->name + k + 1; local_len = a->name_len - k - 1; break; }
        }
        return (size_t)snprintf(out, cap, "%s %.*s", a->prefix, (int)local_len, (const char *)local);
    }
    return (size_t)snprintf(out, cap, "%.*s", (int)local_len, (const char *)local);
}

static int attr_cmp(const void *a, const void *b) {
    char x[1024], y[1024];
    printed_name(a, x, sizeof x);
    printed_name(b, y, sizeof y);
    return strcmp(x, y);
}

// Namespace designator per the html5lib format: HTML nodes are bare, SVG and
// MathML nodes are prefixed ("svg title", "math mi").
static const char *ns_prefix(lxb_dom_element_t *el) {
    switch (lxb_dom_interface_node(el)->ns) {
        case LXB_NS_SVG:  return "svg ";
        case LXB_NS_MATH: return "math ";
        default:          return "";
    }
}

static void dump_node(lxb_dom_node_t *node, int depth);

static void dump_element(lxb_dom_element_t *el, int depth) {
    size_t len;
    const lxb_char_t *name = lxb_dom_element_qualified_name(el, &len);

    print_indent(depth);
    printf("<%s%.*s>\n", ns_prefix(el), (int)len, (const char *)name);

    attr_t attrs[256];
    size_t count = 0;
    for (lxb_dom_attr_t *attr = lxb_dom_element_first_attribute(el);
         attr != NULL && count < 256;
         attr = lxb_dom_element_next_attribute(attr)) {
        size_t nlen = 0, vlen = 0;
        const lxb_char_t *aname = lxb_dom_attr_qualified_name(attr, &nlen);
        const lxb_char_t *avalue = lxb_dom_attr_value(attr, &vlen);
        attrs[count].name = aname;
        attrs[count].name_len = nlen;
        attrs[count].value = avalue == NULL ? (const lxb_char_t *)"" : avalue;
        attrs[count].value_len = avalue == NULL ? 0 : vlen;
        switch (attr->node.ns) {
            case LXB_NS_XLINK: attrs[count].prefix = "xlink"; break;
            case LXB_NS_XML:   attrs[count].prefix = "xml";   break;
            case LXB_NS_XMLNS: attrs[count].prefix = "xmlns"; break;
            default:           attrs[count].prefix = NULL;    break;
        }
        count++;
    }
    qsort(attrs, count, sizeof(attr_t), attr_cmp);
    for (size_t i = 0; i < count; i++) {
        print_indent(depth + 1);
        // html5lib prints a namespaced attribute as "<namespace prefix> <local
        // name>" (so the xmlns attribute itself is "xmlns xmlns"); an
        // attribute on an HTML element keeps its literal name, colon included.
        char printed[1024];
        printed_name(&attrs[i], printed, sizeof printed);
        fputs(printed, stdout);
        fputs("=\"", stdout);
        print_raw(attrs[i].value, attrs[i].value_len);
        fputs("\"\n", stdout);
    }

    if (lxb_dom_interface_node(el)->ns == LXB_NS_HTML &&
        lxb_dom_interface_node(el)->local_name == LXB_TAG_TEMPLATE) {
        lxb_html_template_element_t *tpl = lxb_html_interface_template(el);
        print_indent(depth + 1);
        fputs("content\n", stdout);
        if (tpl->content != NULL) {
            for (lxb_dom_node_t *child = lxb_dom_interface_node(tpl->content)->first_child;
                 child != NULL;
                 child = child->next) {
                dump_node(child, depth + 2);
            }
        }
    }

    for (lxb_dom_node_t *child = lxb_dom_interface_node(el)->first_child;
         child != NULL;
         child = child->next) {
        dump_node(child, depth + 1);
    }
}

static void dump_node(lxb_dom_node_t *node, int depth) {
    switch (node->type) {
        case LXB_DOM_NODE_TYPE_ELEMENT:
            dump_element(lxb_dom_interface_element(node), depth);
            break;

        case LXB_DOM_NODE_TYPE_TEXT: {
            size_t len;
            const lxb_char_t *data = lxb_dom_node_text_content(node, &len);
            print_indent(depth);
            fputc('"', stdout);
            print_raw(data, len);
            fputs("\"\n", stdout);
            break;
        }

        case LXB_DOM_NODE_TYPE_COMMENT: {
            lxb_dom_comment_t *comment = lxb_dom_interface_comment(node);
            print_indent(depth);
            fputs("<!-- ", stdout);
            print_raw(comment->char_data.data.data, comment->char_data.data.length);
            fputs(" -->\n", stdout);
            break;
        }

        case LXB_DOM_NODE_TYPE_DOCUMENT_TYPE: {
            lxb_dom_document_type_t *dt = lxb_dom_interface_document_type(node);
            size_t nlen = 0, plen = 0, slen = 0;
            const lxb_char_t *name = lxb_dom_document_type_name(dt, &nlen);
            const lxb_char_t *pub = lxb_dom_document_type_public_id(dt, &plen);
            const lxb_char_t *sys = lxb_dom_document_type_system_id(dt, &slen);
            print_indent(depth);
            printf("<!DOCTYPE %.*s", (int)nlen, (const char *)name);
            if (plen > 0 || slen > 0) {
                printf(" \"%.*s\" \"%.*s\"", (int)plen, (const char *)pub,
                       (int)slen, (const char *)sys);
            }
            fputs(">\n", stdout);
            break;
        }

        default:
            break;
    }
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: lexbor_dump file.html\n");
        return 2;
    }
    FILE *f = fopen(argv[1], "rb");
    if (f == NULL) {
        perror("open");
        return 1;
    }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = malloc((size_t)size + 1);
    if (buf == NULL || fread(buf, 1, (size_t)size, f) != (size_t)size) {
        fprintf(stderr, "lexbor_dump: read failed\n");
        return 1;
    }
    fclose(f);

    lxb_html_document_t *doc = lxb_html_document_create();
    if (lxb_html_document_parse(doc, (const lxb_char_t *)buf, (size_t)size) != LXB_STATUS_OK) {
        fprintf(stderr, "lexbor_dump: parse failed\n");
        return 1;
    }

    // Skip the document node itself; its children (doctype, <html>) are the
    // top-level entries in the html5lib format.
    for (lxb_dom_node_t *child = lxb_dom_interface_node(doc)->first_child;
         child != NULL;
         child = child->next) {
        dump_node(child, 0);
    }
    return 0;
}
