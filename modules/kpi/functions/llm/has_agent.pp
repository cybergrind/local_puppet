# A shell test for kpi::llm's execs that succeeds when the coding agent $agent
# is really installed: sbox's displaced original, or an $agent on PATH that
# isn't sbox. `command -v` alone is not enough: `sbox install` puts a wrapper
# in place of every agent on its list, installed or not.
function kpi::llm::has_agent(String $agent) >> String {
  @("SH"/$L)
    { test -e "\$HOME/.local/share/sbox/real/${agent}" || \
    { p=\$(command -v ${agent}) && [ "\$(basename "\$(readlink -f "\$p")")" != sbox ]; }; }
    | SH
}
