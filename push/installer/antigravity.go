package installer

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
)

// AgyHookName is our top-level key in Antigravity's hooks.json, whose keys
// name hooks. The name marks the entry as ours, so it carries no tag.
const AgyHookName = "rootshell-push"

// AgyInstalled reports whether the Antigravity CLI has run for this user.
// Project .agents/ is shared with other tools, so it never signals agy.
func AgyInstalled() bool {
	home, err := os.UserHomeDir()
	if err != nil {
		return false
	}
	st, err := os.Stat(filepath.Join(home, ".gemini", "antigravity-cli"))
	return err == nil && st.IsDir()
}

func agyEntry() map[string]any {
	return map[string]any{
		"Stop": []any{map[string]any{"type": "command", "command": Agy.command(), "timeout": HookTimeout}},
	}
}

// agyIsCurrent ignores the user's "enabled" switch and compares through a
// JSON round trip so decoded json.Number timeouts match.
func agyIsCurrent(doc map[string]any) bool {
	old, ok := doc[AgyHookName].(map[string]any)
	if !ok {
		return false
	}
	rest := map[string]any{}
	for k, v := range old {
		if k != "enabled" {
			rest[k] = v
		}
	}
	return reflect.DeepEqual(normalizeJSON(rest), normalizeJSON(agyEntry()))
}

// installAgy refreshes the handler but keeps a user's "enabled": false.
func installAgy(doc map[string]any) bool {
	if agyIsCurrent(doc) {
		return false
	}
	entry := agyEntry()
	if old, ok := doc[AgyHookName].(map[string]any); ok {
		if enabled, ok := old["enabled"]; ok {
			entry["enabled"] = enabled
		}
	}
	doc[AgyHookName] = entry
	return true
}

func uninstallAgy(doc map[string]any) bool {
	if _, ok := doc[AgyHookName]; !ok {
		return false
	}
	delete(doc, AgyHookName)
	return true
}

func normalizeJSON(v any) any {
	raw, err := json.Marshal(v)
	if err != nil {
		return nil
	}
	var out any
	if json.Unmarshal(raw, &out) != nil {
		return nil
	}
	return out
}
