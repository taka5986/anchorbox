# bash completion for anchorbox. Source from your shell startup file.
_anchorbox_complete() {
  local cur
  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"
  local cmds="init profiles show render create start stop status enter apply destroy check gateway doctor version help"
  if [[ ${COMP_CWORD} -eq 1 ]]; then
    # shellcheck disable=SC2207
    COMPREPLY=($(compgen -W "$cmds" -- "$cur"))
    return 0
  fi
  if [[ ${COMP_WORDS[1]} == gateway && ${COMP_CWORD} -eq 2 ]]; then
    # shellcheck disable=SC2207
    COMPREPLY=($(compgen -W "install uninstall start stop restart status logs" -- "$cur"))
  fi
}
complete -F _anchorbox_complete anchorbox
