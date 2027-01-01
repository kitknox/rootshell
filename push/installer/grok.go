package installer

// GrokHas reports whether a hook of Grok's own covers event, for the user or
// the project in the current directory.
func GrokHas(event string) bool {
	for _, project := range []bool{false, true} {
		path, err := Path(Grok, project)
		if err != nil {
			continue
		}
		doc, _, err := load(path)
		if err != nil {
			continue
		}
		for _, g := range asList(hooksMap(doc)[event]) {
			if groupHasOurs(g) {
				return true
			}
		}
	}
	return false
}
