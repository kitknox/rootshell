package installer

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestGrokHasPerEventAndScope(t *testing.T) {
	path := setupHome(t, Grok, "")
	t.Chdir(t.TempDir())
	check := func(name string, want ...string) {
		t.Helper()
		for _, event := range Grok.events() {
			if got := GrokHas(event); got != slices.Contains(want, event) {
				t.Fatalf("%s: %s %v", name, event, got)
			}
		}
		if GrokHas("") {
			t.Fatalf("%s: no event", name)
		}
	}
	check("none")
	// Edited hooks cover only what they still have, in either scope.
	write := func(path, event string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			t.Fatal(err)
		}
		doc := `{"hooks":{"` + event + `":[{"hooks":[{"type":"command","command":"rootshell-notify hook --agent grok"}]}]}}`
		if err := os.WriteFile(path, []byte(doc), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write(path, "PreToolUse")
	check("user question only", "PreToolUse")
	project, _ := Path(Grok, true)
	write(project, "Stop")
	check("split across scopes", "PreToolUse", "Stop")
	if _, err := Install(Grok, true); err != nil {
		t.Fatal(err)
	}
	check("project", Grok.events()...)
}
