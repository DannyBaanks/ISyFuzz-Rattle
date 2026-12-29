#!/usr/bin/env bash
# Mirror the direct interface, logic, contracts and theorem steps of the pinned Bazel rules.
set -euo pipefail
root=/tool/rattle
compiler=$root/build/rattle
lib=$root/library
libraries=core,os,access,heap,global,alloc,std
logic=(--logic-hashes /work/hashes)
load_logic() {
    while read -r path name; do
        case "$path" in
            antt:std) folder=/tool/antt/lib ;;
            antt:native) folder=/tool/antt/lib/native ;;
            antt:text) folder=/tool/antt/lib/native-text ;;
            antt:reals) folder=/tool/antt/lib/reals ;;
            antt:*) folder=/tool/antt/port/${path#antt:} ;;
            *) folder="$root/$path" ;;
        esac
        folder="$folder/src"
        logic+=(--logic "$name=$folder")
        if [[ $1 == hash ]]; then
            mapfile -t files < <(cd "$folder" && find -L . -type f -name '*.antt' -printf '%P\n' | sort)
            ((${#files[@]})) || { echo "Missing $folder" >&2; exit 2; }
            bash "$root/bazel/hash_library.sh" "$name" "$folder" "${files[@]}" >> hashes
        fi
    done < <(sed -nE 's@^ +"//([^"]+)": "([a-zA-Z0-9_]+)",@\1 \2@p' "$root/bazel/BUILD.bazel")
}
case "$1" in
    interfaces|objects)
        for crate in core os access heap global alloc std; do
            args=()
            case "$crate" in
                core) deps='' ;;
                access) deps='core os' ;;
                heap) deps='core access os' ;;
                alloc) deps='core global' ;;
                std) deps='core access alloc global heap os' ;;
                *) deps=core ;;
            esac
            for dep in $deps; do
                args+=(--interface "$dep.rti")
                args+=(--codegen-interface "$dep.rtc")
            done
            if [[ $1 == interfaces ]]; then
                "$compiler" interface --crate-name "$crate" --library-crates "$crate" --threads 2 --output "$crate.rti" --codegen-output "$crate.rtc" "${args[@]}" "$lib/$crate/src/lib.rt"
            else
                "$compiler" object --baseline --crate-name "$crate" --library-crates "$crate" --threads 2 --output "$crate.rto" "${args[@]}" "$lib/$crate/src/lib.rt"
            fi
        done ;;
    logic)
        test ! -e hashes
        load_logic hash
        "$compiler" logic --crate-name checked_logic --threads 4 --output checked "${logic[@]}" ;;
    core)
        load_logic read
        specs=()
        while read -r file; do
            case "$file" in
                specs/*) name=${file#specs/} ;;
                lemmas/*) name=Lemmas/${file#lemmas/} ;;
                *) name=../$file ;;
            esac
            specs+=(--antt "$name=$lib/core/$file")
        done < <(cd "$lib/core" && find -L specs proofs -name '*.antt' | grep -E '^(specs/|lemmas/|proofs/Impls(\.antt|/))' | sort)
        "$compiler" contracts --crate-name core --library-crates core --threads 3 --output core.contracts "${logic[@]}" --checked-logic checked --max-type-depth 2 "${specs[@]}" --untracked "$lib/core/src/lib.rt" ;;
    prove)
        load_logic read
        "$compiler" theorem --crate-name wallet --threads 2 --output "$2/wallet.theorem" "${logic[@]}" --checked-logic checked --interface core.rti --codegen-interface core.rtc --contracts core.contracts --antt "Lib.antt=$2/Lib.antt" --untracked "$2/wallet.rt" ;;
    build)
        args=()
        for c in core os access heap global alloc std; do args+=("$c=$c.rti"); done
        "$compiler" build --baseline --unproved --crate-name app --output "$2/app" --library-crates "$libraries" "${args[@]}" "app=$2/main.rt,core,std" ;;
    *) exit 2 ;;
esac
