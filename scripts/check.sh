#!/bin/sh
# Runs Oro's mechanical source guards.
set -e
cd "$(dirname "$0")/.."
# Colours and opacities live in Design.swift and Brand.swift (see
# Brand/design-system.html). Fail if a view sets one directly.
if find Sources -name '*.swift' ! -path Sources/Oro/Design.swift ! -path Sources/Oro/Brand.swift \
    -exec grep -nE 'Color\(|NSColor\(|\.opacity\([0-9.]|withAlphaComponent\([0-9.]|\.(white|black|red|green|blue|orange|pink|gray)\b' /dev/null {} + | grep .; then
  echo "Use a value from Design.swift or Brand.swift instead of the colour above." >&2
  exit 1
fi
# Chrome and Electron rebuild a text box's Accessibility object, so comparing two
# with CFEqual calls the same box different and the paste is refused. Fail if code
# outside Focus.swift does that instead of calling Focus.same(as:).
if find Sources -name '*.swift' ! -path Sources/Oro/Focus.swift -exec grep -nE 'CFEqual\(' /dev/null {} + | grep .; then
  echo "Compare text boxes with Focus.same(as:), not CFEqual." >&2
  exit 1
fi
