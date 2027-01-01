// Package installer installs rootshell-notify hooks and agent extensions,
// preserving configuration and extensions belonging to the user.
package installer

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/kitknox/rootshell/push/config"
)

const (
	Tag         = "push"
	TagKey      = "_rootshell"
	Command     = "rootshell-notify hook"
	HookTimeout = 10

	CodexTrustNote = "Codex requires you to trust new hooks: run `codex` then `/hooks`, review the rootshell entry and mark it trusted."
)

type Tool string

const (
	ClaudeCode Tool = "claude-code"
	Codex      Tool = "codex"
	Pi         Tool = "pi"
	OMP        Tool = "omp"
	Hermes     Tool = "hermes"
	Agy        Tool = "agy"
	Grok       Tool = "grok"
)

var Tools = []Tool{ClaudeCode, Codex, Pi, OMP, Hermes, Agy, Grok}

func ParseTool(s string) (Tool, error) {
	switch Tool(s) {
	case ClaudeCode, Codex, Pi, OMP, Hermes, Agy, Grok:
		return Tool(s), nil
	}
	return "", fmt.Errorf("unknown tool %q (want claude-code, codex, pi, omp, hermes, agy or grok)", s)
}

func (t Tool) Name() string {
	switch t {
	case Codex:
		return "Codex"
	case Pi:
		return "Pi"
	case OMP:
		return "OMP"
	case Hermes:
		return "Hermes"
	case Agy:
		return "Antigravity"
	case Grok:
		return "Grok"
	}
	return "Claude Code"
}

func (t Tool) events() []string {
	if t == Codex {
		return []string{"Stop"}
	}
	if t == Grok {
		return []string{"Stop", "StopFailure", "Notification", "PreToolUse"}
	}
	return []string{"Stop", "Notification", "PreToolUse"}
}

func (t Tool) command() string {
	return Command + " --agent " + string(t)
}

// hookAsync is the entry's "async" value, nil to leave the key out.
func (t Tool) hookAsync() any {
	// Codex exec tears down async hooks on exit, and Grok reports the key as
	// an error. Their synchronous sender only hands the payload to a detached
	// child, so they barely wait.
	switch t {
	case Codex:
		return false
	case Grok:
		return nil
	}
	return true
}

// matcher restricts an event to what should notify; PreToolUse only fires for
// questions. Grok also raises a Notification for those, without their text.
func (t Tool) matcher(event string) string {
	switch {
	case event == "PreToolUse" && t == Grok:
		return "ask_user_question|AskQuestion"
	case event == "PreToolUse":
		return "AskUserQuestion"
	case event == "Notification" && t == Grok:
		return "permission_prompt"
	}
	return ""
}

// Path returns the hook file for the tool, project-local when project is set.
func Path(t Tool, project bool) (string, error) {
	dir, err := ConfigDir(t, project)
	if err != nil {
		return "", err
	}
	switch t {
	case Hermes:
		return filepath.Join(dir, "plugins", "rootshell-push", "__init__.py"), nil
	case Pi, OMP:
		return filepath.Join(dir, "extensions", "rootshell-push.ts"), nil
	case Grok:
		// Grok reads every file in this directory, so ours holds only our hooks.
		return filepath.Join(dir, "hooks", "rootshell-push.json"), nil
	case Codex, Agy:
		return filepath.Join(dir, "hooks.json"), nil
	default:
		return filepath.Join(dir, "settings.json"), nil
	}
}

type Result struct {
	Path    string
	Changed bool
}

type Status struct {
	Tool      Tool
	Path      string
	Exists    bool
	Installed bool
	// Outdated means a managed hook is present but differs from this version's.
	Outdated bool
}

func Install(t Tool, project bool) (Result, error) {
	if t == Hermes {
		return applyHermes(project, false)
	}
	if isExtension(t) {
		return applyExtension(t, project, false)
	}
	if t == Agy {
		return apply(t, project, installAgy)
	}
	return apply(t, project, func(doc map[string]any) bool { return install(doc, t) })
}

func Uninstall(t Tool, project bool) (Result, error) {
	if t == Hermes {
		return applyHermes(project, true)
	}
	if isExtension(t) {
		return applyExtension(t, project, true)
	}
	if t == Agy {
		return apply(t, project, uninstallAgy)
	}
	return apply(t, project, uninstall)
}

func GetStatus(t Tool, project bool) (Status, error) {
	path, err := Path(t, project)
	if err != nil {
		return Status{}, err
	}
	st := Status{Tool: t, Path: path}
	if t == Hermes {
		if err := checkHermesPath(path); err != nil {
			st.Exists = true
			return st, err
		}
		current, owned := true, true
		for _, file := range hermesFiles(path) {
			raw, exists, err := readExtension(file.path)
			if err != nil {
				return st, err
			}
			st.Exists = st.Exists || exists
			if !exists || !bytes.Equal(raw, file.source) {
				current = false
			}
			if exists && !ownedHermesFile(file, raw) {
				owned = false
			}
		}
		st.Installed = current
		st.Outdated = !current && st.Exists && owned
		return st, nil
	}
	if isExtension(t) {
		raw, exists, err := readExtension(path)
		st.Exists = exists
		st.Installed = exists && bytes.Equal(raw, extensionSource(t))
		st.Outdated = exists && !st.Installed && ownedExtension(raw, t)
		return st, err
	}
	doc, exists, err := load(path)
	if err != nil {
		return st, err
	}
	st.Exists = exists
	if t == Agy {
		_, ours := doc[AgyHookName]
		st.Installed = agyIsCurrent(doc)
		st.Outdated = ours && !st.Installed
		return st, nil
	}
	st.Installed = installed(doc, t)
	st.Outdated = !st.Installed && hasOurs(doc)
	return st, nil
}

// OnPath reports whether rootshell-notify resolves on $PATH.
func OnPath() (string, bool) {
	p, err := exec.LookPath("rootshell-notify")
	return p, err == nil
}

func apply(t Tool, project bool, mutate func(map[string]any) bool) (Result, error) {
	path, err := Path(t, project)
	if err != nil {
		return Result{}, err
	}
	doc, exists, err := load(path)
	if err != nil {
		return Result{Path: path}, err
	}
	original, _ := os.ReadFile(path)
	if !mutate(doc) {
		return Result{Path: path}, nil
	}
	if exists {
		if _, err := os.Stat(path + ".bak"); errors.Is(err, os.ErrNotExist) {
			if err := config.WriteFileAtomic(path+".bak", original, 0o600); err != nil {
				return Result{Path: path}, err
			}
		}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(doc); err != nil {
		return Result{Path: path}, err
	}
	perm := os.FileMode(0o600)
	if st, err := os.Stat(path); err == nil {
		perm = st.Mode().Perm()
	}
	if err := config.WriteFileAtomic(path, buf.Bytes(), perm); err != nil {
		return Result{Path: path}, err
	}
	return Result{Path: path, Changed: true}, nil
}

func load(path string) (map[string]any, bool, error) {
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]any{}, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	doc := map[string]any{}
	if len(bytes.TrimSpace(raw)) == 0 {
		return doc, true, nil
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	if err := dec.Decode(&doc); err != nil {
		return nil, true, fmt.Errorf("%s: %w", path, err)
	}
	if doc == nil {
		return nil, true, fmt.Errorf("%s: top-level value must be a JSON object", path)
	}
	return doc, true, nil
}

func ourEntry(event string, t Tool) map[string]any {
	h := map[string]any{"type": "command", "command": t.command(), "timeout": HookTimeout, TagKey: Tag}
	if async := t.hookAsync(); async != nil {
		h["async"] = async
	}
	g := map[string]any{"hooks": []any{h}}
	if m := t.matcher(event); m != "" {
		g["matcher"] = m
	}
	return g
}

// isOurs also matches the exact commands we install, since tools that rewrite
// the settings file can drop the tag. Anything appended makes it the user's.
func isOurs(h any) bool {
	m, ok := h.(map[string]any)
	if !ok {
		return false
	}
	if m[TagKey] == Tag {
		return true
	}
	cmd, _ := m["command"].(string)
	cmd = strings.Join(strings.Fields(cmd), " ")
	return cmd == Command || cmd == ClaudeCode.command() || cmd == Codex.command() || cmd == Grok.command()
}

// groupMatcher keys deduplication: copies under different matchers cover different events.
func groupMatcher(g map[string]any) string {
	s, _ := g["matcher"].(string)
	return s
}

func groupHasOurs(g any) bool {
	m, ok := g.(map[string]any)
	if !ok {
		return false
	}
	inner, _ := m["hooks"].([]any)
	for _, h := range inner {
		if isOurs(h) {
			return true
		}
	}
	return false
}

func hookIsCurrent(h any, t Tool) bool {
	m, ok := h.(map[string]any)
	return ok && m[TagKey] == Tag && m["type"] == "command" && m["command"] == t.command() && m["async"] == t.hookAsync() && timeoutIsCurrent(m["timeout"], HookTimeout)
}

func timeoutIsCurrent(v any, want int) bool {
	switch n := v.(type) {
	case int:
		return n == want
	case float64:
		return n == float64(want)
	case json.Number:
		i, err := n.Int64()
		return err == nil && i == int64(want)
	default:
		return false
	}
}

func hooksMap(doc map[string]any) map[string]any {
	m, _ := doc["hooks"].(map[string]any)
	return m
}

// installed requires every event to have our hook, all current, at most one per matcher.
func installed(doc map[string]any, t Tool) bool {
	hooks := hooksMap(doc)
	for _, ev := range t.events() {
		seen := map[string]bool{}
		for _, g := range asList(hooks[ev]) {
			m, _ := g.(map[string]any)
			for _, h := range asList(m["hooks"]) {
				if !isOurs(h) {
					continue
				}
				if seen[groupMatcher(m)] || !hookIsCurrent(h, t) {
					return false
				}
				seen[groupMatcher(m)] = true
			}
		}
		if len(seen) == 0 {
			return false
		}
	}
	return true
}

func hasOurs(doc map[string]any) bool {
	for _, v := range hooksMap(doc) {
		for _, g := range asList(v) {
			if groupHasOurs(g) {
				return true
			}
		}
	}
	return false
}

func asList(v any) []any {
	l, _ := v.([]any)
	return l
}

func install(doc map[string]any, t Tool) bool {
	hooks := hooksMap(doc)
	if hooks == nil {
		hooks = map[string]any{}
	}
	changed := false
	for _, ev := range t.events() {
		// Refresh the first of our hooks per matcher and drop further copies under it.
		var kept []any
		seen := map[string]bool{}
		evChanged := false
		for _, g := range asList(hooks[ev]) {
			m, ok := g.(map[string]any)
			if !ok || !groupHasOurs(m) {
				kept = append(kept, g)
				continue
			}
			matcher := groupMatcher(m)
			var inner []any
			for _, h := range asList(m["hooks"]) {
				if !isOurs(h) {
					inner = append(inner, h)
					continue
				}
				if seen[matcher] {
					evChanged = true
					continue
				}
				seen[matcher] = true
				hm := h.(map[string]any)
				if !hookIsCurrent(hm, t) {
					hm["type"] = "command"
					hm["command"] = t.command()
					if async := t.hookAsync(); async != nil {
						hm["async"] = async
					} else {
						delete(hm, "async")
					}
					hm["timeout"] = HookTimeout
					hm[TagKey] = Tag
					evChanged = true
				}
				inner = append(inner, hm)
			}
			if len(inner) > 0 {
				m["hooks"] = inner
				kept = append(kept, m)
			}
		}
		if len(seen) == 0 {
			kept = append(kept, ourEntry(ev, t))
			evChanged = true
		}
		if evChanged {
			hooks[ev] = kept
			changed = true
		}
	}
	if changed {
		doc["hooks"] = hooks
	}
	return changed
}

func uninstall(doc map[string]any) bool {
	hooks := hooksMap(doc)
	if hooks == nil {
		return false
	}
	changed := false
	for ev, v := range hooks {
		groups, ok := v.([]any)
		if !ok {
			continue
		}
		var kept []any
		touched := false
		for _, g := range groups {
			m, ok := g.(map[string]any)
			if !ok || !groupHasOurs(g) {
				kept = append(kept, g)
				continue
			}
			changed, touched = true, true
			var inner []any
			for _, h := range asList(m["hooks"]) {
				if !isOurs(h) {
					inner = append(inner, h)
				}
			}
			if len(inner) > 0 {
				m["hooks"] = inner
				kept = append(kept, m)
			}
		}
		if !touched {
			continue
		}
		if len(kept) == 0 {
			delete(hooks, ev)
		} else {
			hooks[ev] = kept
		}
	}
	if changed && len(hooks) == 0 {
		delete(doc, "hooks")
	}
	return changed
}
