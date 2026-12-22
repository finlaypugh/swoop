# Shared helpers. Failures are written as annotations so they can be read through the API.
annotate() { # $1 = title, $2 = log file
  local body
  body=$( { grep -E "error:|warning:|failed|XCTAssert|fatal" "$2" | head -60; echo "--- tail ---"; tail -40 "$2"; } | head -c 30000 )
  body=${body//'%'/'%25'}
  body=${body//$'\r'/'%0D'}
  body=${body//$'\n'/'%0A'}
  echo "::error title=$1::$body"
}
