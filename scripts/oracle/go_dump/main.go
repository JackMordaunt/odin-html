// go_dump prints the tree golang.org/x/net/html builds for a file in the
// html5lib tree-construction format. It is a second oracle beside lexbor_dump:
// when the two oracles disagree with each other, a divergence from odin-html
// says nothing about which implementation is wrong.
//
// Known format gaps: x/net/html does not distinguish a missing DOCTYPE public
// or system id from an empty one, and it does not emit processing
// instructions. difffuzz inputs avoid both.
package main

import (
	"bufio"
	"fmt"
	"os"
	"sort"
	"strings"

	"golang.org/x/net/html"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: go_dump file.html")
		os.Exit(2)
	}
	f, err := os.Open(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, "go_dump:", err)
		os.Exit(1)
	}
	defer f.Close()
	doc, err := html.ParseWithOptions(f, html.ParseOptionEnableScripting(false))
	if err != nil {
		fmt.Fprintln(os.Stderr, "go_dump:", err)
		os.Exit(1)
	}
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()
	for c := doc.FirstChild; c != nil; c = c.NextSibling {
		dump(w, c, 0)
	}
}

func indent(w *bufio.Writer, depth int) {
	w.WriteString("| ")
	w.WriteString(strings.Repeat("  ", depth))
}

func attrName(a html.Attribute) string {
	if a.Namespace != "" {
		return a.Namespace + " " + a.Key
	}
	return a.Key
}

func dump(w *bufio.Writer, n *html.Node, depth int) {
	switch n.Type {
	case html.DoctypeNode:
		indent(w, depth)
		w.WriteString("<!DOCTYPE " + n.Data)
		var pub, sys string
		for _, a := range n.Attr {
			switch a.Key {
			case "public":
				pub = a.Val
			case "system":
				sys = a.Val
			}
		}
		if pub != "" || sys != "" {
			fmt.Fprintf(w, " %q %q", pub, sys)
		}
		w.WriteString(">\n")
	case html.CommentNode:
		indent(w, depth)
		w.WriteString("<!-- " + n.Data + " -->\n")
	case html.TextNode:
		indent(w, depth)
		w.WriteString("\"" + n.Data + "\"\n")
	case html.ElementNode:
		indent(w, depth)
		w.WriteString("<")
		if n.Namespace != "" {
			w.WriteString(n.Namespace + " ")
		}
		w.WriteString(n.Data + ">\n")
		attrs := make([]html.Attribute, len(n.Attr))
		copy(attrs, n.Attr)
		sort.SliceStable(attrs, func(i, j int) bool {
			return attrName(attrs[i]) < attrName(attrs[j])
		})
		for _, a := range attrs {
			indent(w, depth+1)
			fmt.Fprintf(w, "%s=\"%s\"\n", attrName(a), a.Val)
		}
		childDepth := depth + 1
		if n.Namespace == "" && n.Data == "template" {
			indent(w, depth+1)
			w.WriteString("content\n")
			childDepth++
		}
		for c := n.FirstChild; c != nil; c = c.NextSibling {
			dump(w, c, childDepth)
		}
	}
}
