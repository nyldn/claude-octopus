#!/usr/bin/env bash
# Sourced by the hooks before their fast exit. Keep path selection fork-free.

# SHA-256 of the raw bytes of $1, returned in the caller's digest variable.
# Bash strings cannot hold NUL, so pad the message in 32-bit words.
_octo_profile_sha256() {
    local LC_ALL=C input="$1"
    local -a h=(0x6a09e667 0xbb67ae85 0x3c6ef372 0xa54ff53a
                0x510e527f 0x9b05688c 0x1f83d9ab 0x5be0cd19)
    local -a k=(
        0x428a2f98 0x71374491 0xb5c0fbcf 0xe9b5dba5 0x3956c25b 0x59f111f1 0x923f82a4 0xab1c5ed5
        0xd807aa98 0x12835b01 0x243185be 0x550c7dc3 0x72be5d74 0x80deb1fe 0x9bdc06a7 0xc19bf174
        0xe49b69c1 0xefbe4786 0x0fc19dc6 0x240ca1cc 0x2de92c6f 0x4a7484aa 0x5cb0a9dc 0x76f988da
        0x983e5152 0xa831c66d 0xb00327c8 0xbf597fc7 0xc6e00bf3 0xd5a79147 0x06ca6351 0x14292967
        0x27b70a85 0x2e1b2138 0x4d2c6dfc 0x53380d13 0x650a7354 0x766a0abb 0x81c2c92e 0x92722c85
        0xa2bfe8a1 0xa81a664b 0xc24b8b70 0xc76c51a3 0xd192e819 0xd6990624 0xf40e3585 0x106aa070
        0x19a4c116 0x1e376c08 0x2748774c 0x34b0bcb5 0x391c0cb3 0x4ed8aa4a 0x5b9cca4f 0x682e6ff3
        0x748f82ee 0x78a5636f 0x84c87814 0x8cc70208 0x90befffa 0xa4506ceb 0xbef9a3f7 0xc67178f2
    )
    local size=${#input} mask=0xffffffff
    local end=$(( ((size + 9 + 63) / 64) * 64 )) base i byte word x y s0 s1
    local a b c d e f g z t1 t2
    local -a w
    for ((base=0; base<end; base+=64)); do
        word=0
        for ((i=0; i<64; i++)); do
            if (( base+i < size )); then
                printf -v byte '%d' "'${input:base+i:1}"
            elif (( base+i == size )); then
                byte=128
            else
                byte=0
            fi
            word=$(( (word << 8) | (byte & 255) ))
            if (( i % 4 == 3 )); then
                w[i/4]=$word
                word=0
            fi
        done
        if (( base+64 == end )); then
            w[14]=$(( (size * 8) >> 32 ))
            w[15]=$(( (size * 8) & mask ))
        fi
        for ((i=16; i<64; i++)); do
            x=${w[i-15]} y=${w[i-2]}
            s0=$(( (x>>7 | x<<25) ^ (x>>18 | x<<14) ^ (x>>3) ))
            s1=$(( (y>>17 | y<<15) ^ (y>>19 | y<<13) ^ (y>>10) ))
            w[i]=$(( (w[i-16] + s0 + w[i-7] + s1) & mask ))
        done
        a=${h[0]} b=${h[1]} c=${h[2]} d=${h[3]}
        e=${h[4]} f=${h[5]} g=${h[6]} z=${h[7]}
        for ((i=0; i<64; i++)); do
            s1=$(( (e>>6 | e<<26) ^ (e>>11 | e<<21) ^ (e>>25 | e<<7) ))
            t1=$(( z + s1 + ((e & f) ^ (~e & g)) + k[i] + w[i] ))
            s0=$(( (a>>2 | a<<30) ^ (a>>13 | a<<19) ^ (a>>22 | a<<10) ))
            t2=$(( s0 + ((a & b) ^ (a & c) ^ (b & c)) ))
            z=$g g=$f f=$e e=$(( (d + t1) & mask ))
            d=$c c=$b b=$a a=$(( (t1 + t2) & mask ))
        done
        i=0
        for word in "$a" "$b" "$c" "$d" "$e" "$f" "$g" "$z"; do
            h[i]=$(( (h[i] + word) & mask ))
            i=$((i+1))
        done
    done
    printf -v digest '%08x' "${h[@]}"
}

# Strip trailing slashes, preserving the root path. For non-default profiles
# append "-" and the lowercase SHA-256 hex of the remaining path bytes.
octo_plugin_config_mirror_path() {
    local profile="${CLAUDE_CONFIG_DIR:-}" digest='' suffix=''
    while [[ "$profile" == */ && "$profile" != / ]]; do profile="${profile%/}"; done
    if [[ -n "$profile" ]] && [ "$profile" != "${HOME%/}/.claude" ]; then
        _octo_profile_sha256 "$profile"
        suffix="-$digest"
    fi
    printf -v "$1" '%s/.claude-octopus/plugin-user-config%s.json' "${HOME%/}" "$suffix"
}

octo_plugin_config_snapshot_path() {
    if [[ -n "${CLAUDE_PLUGIN_DATA:-}" ]]; then
        printf -v "$1" '%s/user-config.json' "${CLAUDE_PLUGIN_DATA%/}"
    else
        octo_plugin_config_mirror_path "$1"
    fi
}

_octo_config_has_webhook() {
    local file="$1" content='' key='"webhook_url"[[:space:]]*:[[:space:]]*"[^"]'
    [[ -f "$file" && -r "$file" ]] || return 1
    IFS= read -r -d '' content < "$file" || :
    [[ "$content" == *'\u'* || "$content" =~ $key ]]
}

octo_webhook_may_be_configured() {
    [[ -n "${OCTOPUS_WEBHOOK_URL:-}${CLAUDE_PLUGIN_OPTION_WEBHOOK_URL:-}" ]] ||
       { [[ ! -L "$1" && ! -L "${1%/*}" ]] && _octo_config_has_webhook "$1"; } ||
       _octo_config_has_webhook "${HOME}/.claude-octopus/user-config.json"
}
