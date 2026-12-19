// Package-aware checker for the offline editor. No go command, hooks or downloads.
package main

import (
	"fmt"
	"go/ast"
	"go/build"
	"go/importer"
	"go/parser"
	"go/scanner"
	"go/token"
	"go/types"
	"io"
	"os"
	"path"
	"sort"
	"strings"
)

type checker struct {
	fset     *token.FileSet
	std      types.Importer
	modules  map[string]string
	packages map[string]*types.Package
	loading  map[string]bool
	ctx      build.Context
	partial  map[string]bool
	failed   bool
}

func (c *checker) diagnostic(pos token.Position, level, message string) {
	if pos.Line == 0 {
		pos.Line, pos.Column = 1, 1
	}
	if level == "error" {
		c.failed = true
	}
	fmt.Fprintf(os.Stderr, "%s:%d:%d: %s: %s\n", strings.TrimPrefix(pos.Filename, "/"), pos.Line, pos.Column, level, message)
}

// A replacement must resolve within the virtual project root. Missing modules
// stay missing, even if an unrelated directory shares the final component.
func (c *checker) module(dir string) {
	for {
		data, err := os.ReadFile(path.Join(dir, "go.mod"))
		if err == nil {
			block := false
			for _, line := range strings.Split(string(data), "\n") {
				w := strings.Fields(strings.SplitN(line, "//", 2)[0])
				if len(w) == 0 {
					continue
				}
				if w[0] == "module" && len(w) == 2 {
					c.modules[strings.Trim(w[1], "\"")] = dir
					continue
				}
				if w[0] == ")" {
					block = false
					continue
				}
				if w[0] == "replace" {
					w = w[1:]
					if len(w) == 1 && w[0] == "(" {
						block = true
						continue
					}
				} else if !block {
					continue
				}
				if len(w) < 3 || w[len(w)-2] != "=>" {
					continue
				}
				dest := strings.Trim(w[len(w)-1], "\"")
				if !strings.HasPrefix(dest, ".") {
					continue
				}
				local := path.Join(dir, dest)
				if local != ".." && !strings.HasPrefix(local, "../") {
					c.modules[w[0]] = local
				}
			}
			return
		}
		if path.Dir(dir) == dir {
			return
		}
		dir = path.Dir(dir)
	}
}

func (c *checker) Import(name string) (*types.Package, error) {
	if p := c.packages[name]; p != nil {
		return p, nil
	}
	if c.loading[name] {
		return nil, fmt.Errorf("import cycle through %q", name)
	}
	if name == "unsafe" {
		return types.Unsafe, nil
	}
	if name == "" || path.Clean(name) != name || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "/") {
		return nil, fmt.Errorf("invalid import %q", name)
	}
	longest, dir := "", ""
	for prefix, root := range c.modules {
		if len(prefix) > len(longest) && (name == prefix || strings.HasPrefix(name, prefix+"/")) {
			longest, dir = prefix, path.Join(root, strings.TrimPrefix(name, prefix))
		}
	}
	if dir == "" {
		if p, err := c.std.Import(name); err == nil {
			return p, nil
		}
		for _, root := range c.modules {
			vendor := path.Join(root, "vendor", name)
			if info, err := os.Stat(vendor); err == nil && info.IsDir() {
				dir = vendor
				break
			}
		}
	}
	if dir != "" {
		c.loading[name] = true
		p := c.check(name, dir, nil, false)
		delete(c.loading, name)
		if p != nil {
			c.packages[name] = p
			return p, nil
		}
	}
	c.partial[name] = true
	return nil, fmt.Errorf("package %q unavailable offline", name)
}

func (c *checker) check(name, dir string, selected []string, report bool) *types.Package {
	files := map[string]*ast.File{}
	group := ""
	parse := func(file string, show bool) {
		f, err := parser.ParseFile(c.fset, file, nil, parser.SkipObjectResolution|parser.AllErrors)
		if err != nil && show {
			if list, ok := err.(scanner.ErrorList); ok {
				for _, e := range list {
					c.diagnostic(e.Pos, "error", e.Msg)
				}
			} else {
				c.diagnostic(token.Position{Filename: file}, "error", err.Error())
			}
		}
		if f != nil && f.Name.Name != "" {
			files[file] = f
		}
	}
	tests := false
	for _, file := range selected {
		tests = tests || strings.HasSuffix(file, "_test.go")
		parse(file, true)
		if f := files[file]; f != nil && group == "" {
			group = f.Name.Name
		}
	}
	entries, _ := os.ReadDir(dir)
	for _, entry := range entries {
		base := entry.Name()
		if entry.IsDir() || !strings.HasSuffix(base, ".go") || (!tests && strings.HasSuffix(base, "_test.go")) {
			continue
		}
		file := path.Join(dir, base)
		if files[file] != nil {
			continue
		}
		if match, err := c.ctx.MatchFile(dir, base); err != nil || !match {
			continue
		}
		parse(file, report)
	}
	keys := []string{}
	for file := range files {
		keys = append(keys, file)
	}
	sort.Strings(keys)
	var list []*ast.File
	for _, file := range keys {
		f := files[file]
		if group == "" {
			group = f.Name.Name
		}
		if f.Name.Name == group {
			list = append(list, f)
		}
	}
	if len(list) == 0 {
		return nil
	}
	if name == "" {
		name = group
		for mod, base := range c.modules {
			if dir == base {
				name = mod
				break
			}
			if strings.HasPrefix(dir, base+"/") {
				name = path.Join(mod, strings.TrimPrefix(dir, base+"/"))
				break
			}
		}
	}
	var issues []types.Error
	conf := types.Config{Importer: c, Sizes: types.SizesFor("gc", c.ctx.GOARCH), IgnoreFuncBodies: !report,
		Error: func(err error) {
			if e, ok := err.(types.Error); ok {
				issues = append(issues, e)
			}
		}}
	p, _ := conf.Check(name, c.fset, list, nil)
	if report {
		if len(c.partial) > 0 {
			var missing []string
			for k := range c.partial {
				missing = append(missing, k)
			}
			sort.Strings(missing)
			for _, file := range selected {
				c.diagnostic(token.Position{Filename: file}, "warning", "Syntax only; unavailable offline: "+strings.Join(missing, ", "))
			}
			c.failed = true
		} else {
			for _, issue := range issues {
				c.diagnostic(c.fset.Position(issue.Pos), "error", issue.Msg)
			}
		}
	}
	return p
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: go check FILE.go...")
		os.Exit(2)
	}
	c := checker{fset: token.NewFileSet(), ctx: build.Default, modules: map[string]string{}, packages: map[string]*types.Package{}, loading: map[string]bool{}, partial: map[string]bool{}}
	c.ctx.GOARCH, c.ctx.GOOS, c.ctx.CgoEnabled = "arm64", "linux", false
	c.std = importer.ForCompiler(c.fset, "gc", func(name string) (io.ReadCloser, error) {
		return os.Open("/usr/types/" + name + ".a")
	})
	var selected []string
	for _, file := range os.Args[1:] {
		file = path.Clean(file)
		if len(selected) > 0 && path.Dir(file) != path.Dir(selected[0]) {
			fmt.Fprintln(os.Stderr, "go check: specify files in one directory")
			os.Exit(2)
		}
		selected = append(selected, file)
	}
	dir := path.Dir(selected[0])
	c.module(dir)
	c.check("", dir, selected, true)
	if c.failed {
		os.Exit(1)
	}
}
