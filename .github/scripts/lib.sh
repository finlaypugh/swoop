# Shared helpers. Works with the bash 3.2 that macOS ships.

# Failures are written as annotations so they can be read through the API. Each part has its own size cap, and the end
# of the log comes first, so that a long list of errors can never push it out.
annotate() { # $1 = title, $2 = log file
  local body
  body=$(
    echo "--- end of log ---"; tail -n 40 "$2" | tail -c 12000
    echo; echo "--- errors ---"; { grep -aE "error:|warning:|failed|XCTAssert|fatal" "$2" || true; } | head -n 60 | head -c 18000
  )
  body=${body//'%'/'%25'}
  body=${body//$'\r'/'%0D'}
  body=${body//$'\n'/'%0A'}
  echo "::error title=$1::$body"
}

# True when any line of the file matches. A grep that fails ends the script instead of counting as "no match".
matches() { # $1 = extended regular expression, $2 = file
  local status=0
  grep -aqE -e "$1" -- "$2" || status=$?
  [ "$status" -le 1 ] || { echo "::error title=Pipeline::grep failed on $2"; exit 1; }
  return "$status"
}

# True while Sources/<folder> still holds nothing but the untouched Module.swift stub. Links count as files. A missing folder is an error.
is_stub() { # $1 = folder
  local other code
  [ -d "Sources/$1" ] || { echo "::error title=Pipeline::Sources/$1 does not exist"; exit 1; }
  other=$(find "Sources/$1" ! -type d ! -path "Sources/$1/Module.swift" ! -name .DS_Store) || exit 1
  [ -z "$other" ] || return 1
  [ -f "Sources/$1/Module.swift" ] || { echo "::error title=Pipeline::Sources/$1 is empty"; exit 1; }
  code=$(sed -e '/^[[:space:]]*\/\//d' -e '/^[[:space:]]*$/d' "Sources/$1/Module.swift") || exit 1
  [ "$code" = "public enum Swoop$1Module {}" ]
}
