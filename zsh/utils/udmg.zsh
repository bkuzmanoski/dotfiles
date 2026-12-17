function udmg() {
  function print_usage() {
    command cat <<-"EOF"
			Usage:
			  udmg [options]

			Options:
			  -a, --all    Include system images
			  -f, --force  Force unmount even if the image is busy
			  -h, --help   Show this help message
		EOF
  }

  local -a flag_all
  local -a flag_force
  local -a flag_help

  if ! zparseopts -D -E -F \
    {a,-all}=flag_all \
    {f,-force}=flag_force \
    {h,-help}=flag_help \
    2>/dev/null; then
    print -u2 "Error: Invalid option(s).\n"
    print_usage >&2

    return 64
  fi

  if (($# > 0)); then
    print -u2 "Error: Unexpected argument: $1\n"
    print_usage >&2

    return 64
  fi

  if ((${#flag_help} > 0)); then
    print_usage
    return 0
  fi

  local raw_output="$(hdiutil info -plist | plutil -convert json -o - - | jq -r '.images[]? | select(."system-entities" != null and (."system-entities" | length) > 0) | "\(.["owner-uid"] // -1)\t\(.["system-entities"][0]["dev-entry"])\t\(.["image-path"])"' 2>/dev/null)"

  if [[ -z "${raw_output}" ]]; then
    print "No mounted DMG images found."
    return 0
  fi

  local -a mounted_dmgs=()
  local -i skipped_count=0

  # Images attached by other users (e.g. root-owned cryptexes, Xcode's Developer Disk Image, simulator runtimes) are
  # treated as system images; their owning daemons typically dissent to being ejected.
  for entry in "${(f)raw_output}"; do
    if ((${#flag_all} == 0)) && [[ "${entry%%$'\t'*}" != "${UID}" ]]; then
      ((skipped_count++))
    else
      mounted_dmgs+=("${entry#*$'\t'}")
    fi
  done

  if ((${#mounted_dmgs[@]} == 0)); then
    if ((skipped_count > 0)); then
      print "No user-mounted DMG images found (skipped ${skipped_count} system image[s])."
    else
      print "No mounted DMG images found."
    fi

    return 0
  fi

  local device
  local dmg_path
  local -i fail_count=0

  for ((i = 1; i <= ${#mounted_dmgs[@]}; i++)); do
    device="${mounted_dmgs[i]%$'\t'*}"
    dmg_path="${mounted_dmgs[i]#*$'\t'}"

    if [[ -z "${device}" ]]; then
      continue
    fi

    local -a eject_command=(diskutil eject)

    if ((${#flag_force} > 0)); then
      eject_command+=(force)
    fi

    eject_command+=("${device}")

    print -P "Unmounting %B${device}%b (${dmg_path:t})..."

    if ! "${eject_command[@]}"; then
      print -u2 -P "%F{1}Error:%f Failed to unmount ${dmg_path}"
      ((fail_count++))
    fi

    if ((i < ${#mounted_dmgs[@]})); then
      print
    fi
  done

  if ((fail_count > 0)); then
    return 1
  fi
}
