#!/usr/bin/env bash

# Checks the Unicon files the Unicon converter generated. The Unicon files are the Goose converter's output translated to
# Unicon procedures, so a project is one program like Goose: the hand written runtime, the Unicon sources of the
# dependencies (META-INF/unicon/src of their jars) and this project are copied to one tree and UniconProgramGenerator
# writes the program (global declarations, the runtime, every file, method dispatchers, field accessors, jr_initProgram
# and main) whole (jprogram.icn) and in parts of about 250 KB and at most 700 declarations (jpart_NNN.icn: the unicon front
# end can not translate a file of megabytes, see MSTKSIZE for the declarations). Unicon checks neither argument counts nor
# that a method exists, so the generator does: a missing class, an unresolved member or a call with a wrong argument
# count is reported and fails the module.
# Then unicon -c translates every part (a syntax error fails) and unicon -u -o jrun.bat links all of them to an icode file
# (no executable: a small batch header and the icode, run by iconx.exe): an undeclared identifier (a procedure or a
# variable nothing declares; Unicon itself only warns and exits 0), an unresolved link reference or any other link output
# fails the module. Then iconx runs it (Tier 3, as GNU Awk, BQN and SML): main runs every static initializer; a Java
# exception one leaves is reported ("Unicon static initializer X left exception E", every such line is printed here) and
# reset, a Unicon run-time error (nonzero exit) fails the module, and so does a run without the count line
# "Unicon static initializers run: N (K left an exception)".
# This project's sources are written to <output>/src.
# Arguments: source_dir output_dir object_dir dependency_dir runtime_dir compiler "flags" artifactId fail_on_error

set -uo pipefail

export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
export LC_ALL=C

source_dir="$(cygpath -u "$1")"
output_dir="$(cygpath -u "$2")"
object_dir="$(cygpath -u "$3")"
dependency_dir="$(cygpath -u "$4")"
runtime_dir="$(cygpath -u "$5")"
compiler="$(cygpath -u "$6")"
read -r -a compiler_flags <<< "$7"
artifact="$8"
fail_on_error="${9:-true}"
generator="G:/mnt/bc/mydev/work/allbinary_src/JavaAsXmlToLanguageLibraryM/src/main/java/org/allbinary/converter/unicon/UniconProgramGenerator.java"

if [ ! -d "$source_dir" ]; then
    echo "No Unicon sources: $source_dir"
    exit 0
fi

rm -rf "$output_dir" "$object_dir"
tree="$object_dir/tree"
mkdir -p "$output_dir/src" "$output_dir/modules/$artifact" "$tree"
cp -R "$source_dir/." "$output_dir/src/"
# The sources again under modules/<artifactId>: all dependency jars are unpacked into one folder, so a class two modules
# have (a platform variant and its No*/Null*/None* stub) is only told apart there
cp -R "$source_dir/." "$output_dir/modules/$artifact/"
cp -R "$runtime_dir/." "$tree/"
if [ -d "$dependency_dir/src" ]; then
    cp -R "$dependency_dir/src/." "$tree/"
fi
# A file more dependency modules have: the one of a module that is not a No*/Null*/None* stub, else the one with more
# functions (a superset satisfies code written against the smaller one), as for Goose
if [ -d "$dependency_dir/modules" ]; then
    perl -e '
        use strict;
        my ($modules, $target) = @ARGV;
        my %candidates;
        opendir(my $dir, $modules) or exit 0;
        my @names = sort grep { !/^\./ && -d "$modules/$_" } readdir($dir);
        closedir($dir);
        for my $module (@names) {
            my @stack = ("");
            while (@stack) {
                my $relative = shift @stack;
                my $path = $relative eq "" ? "$modules/$module" : "$modules/$module/$relative";
                if (-d $path) {
                    opendir(my $sub, $path) or next;
                    push @stack, map { $relative eq "" ? $_ : "$relative/$_" } grep { !/^\./ } readdir($sub);
                    closedir($sub);
                } elsif ($relative =~ /.icn$/) {
                    push @{$candidates{$relative}}, $module;
                }
            }
        }
        sub stub { return $_[0] =~ /^(No|Null|None)[A-Z]/ ? 1 : 0; }
        sub members {
            my ($file) = @_;
            open(my $in, "<", $file) or return 0;
            my $count = 0;
            while (my $line = <$in>) { $count++ if $line =~ /^procedure /; }
            close($in);
            return $count;
        }
        for my $relative (sort keys %candidates) {
            my @list = @{$candidates{$relative}};
            next if @list < 2;
            my $best = $list[0];
            for my $module (@list[1..$#list]) {
                my ($a, $b) = (stub($best), stub($module));
                if ($a != $b) {
                    $best = $module if $a;
                } elsif (members("$modules/$module/$relative") > members("$modules/$best/$relative")) {
                    $best = $module;
                }
            }
            print "Unicon duplicate file $relative: using $best (of @list)\n";
            system("cp", "$modules/$best/$relative", "$target/$relative");
        }
    ' "$dependency_dir/modules" "$tree"
fi
cp -R "$source_dir/." "$tree/"
echo "Unicon files: $(find "$source_dir" -type f -name '*.icn' | wc -l)"

# A deep project folder plus a deep package can pass the Windows 260 character path limit, so the program is made in a
# short temporary copy of the tree
short_tree="$(mktemp -d /tmp/uniconXXXXXX)"
trap 'rm -rf "$short_tree"' EXIT
cp -R "$tree/." "$short_tree/"
cd "$short_tree" || exit 1
generated="$(java "$generator" . jprogram.icn)" || { echo "$generated"; exit 1; }
echo "$generated" | grep -v -E '^Unicon (missing class|unresolved|arity):' | head -20
echo "$generated" | grep -E '^Unicon (missing class|unresolved|arity):' | head -200
# The classes the program has, so an optional dependency adder adds only classes no file defines
grep -h -o -E "^# j(class|interface) [A-Za-z0-9_\$]+" -r --include='*.icn' . | sed 's/^.* //' | sort -u > "$object_dir/defined.txt"
cp jprogram.icn "$object_dir/"

# unicon runs icont from its own folder
export PATH="$(dirname "$compiler"):$PATH"
# The unicon front end is an Icon program; its interpreter stack does not grow and an overflow crashes it (exit 139 with
# no output, or exit 127 "System error at line 674 in tree.icn / unimplemented opcode"): it walks the declarations of a
# file recursively. Without MSTKSIZE the stack is 50000 words or 2% of the free physical memory computed in 32 bits (so it
# changed with the free memory and a part crashed now and then). It walks the statements of a procedure recursively too
# (TrigBase's 4300 line NoDecimalTrigTable constructor needs 100000 to 200000 words). A fixed 8M words (64 MB, reserved
# only when used) translates even a single 500 KB procedure, twice a part (at most 250 KB and 700 declarations).
export MSTKSIZE=8000000
errors=0
parts=(jpart_*.icn)
crash_retries=0
# Runs the compiler. A crash of unicon.exe itself (exit 127 or 139 with no output or with an iconx "System error") is not
# expected any more (see MSTKSIZE); it is run again at most twice, 2 s apart, each reported with "Unicon crash retry" and
# counted in the result line. A real error (a compile or link message) is never run again
run_unicon() {
    local attempt
    for attempt in 1 2 3; do
        unicon_output="$("$compiler" "${compiler_flags[@]}" "$@" 2>&1)"
        unicon_status=$?
        if [ "$unicon_status" = "0" ]; then
            return
        fi
        case "$unicon_status" in 127|139) ;; *) return ;; esac
        if [ -n "$(echo "$unicon_output" | tr -d '[:space:]')" ] && ! echo "$unicon_output" | grep -q '^System error'; then
            return
        fi
        if [ "$attempt" = "3" ]; then
            return
        fi
        crash_retries=$((crash_retries + 1))
        echo "Unicon crash retry: exit $unicon_status, attempt $attempt, MSTKSIZE $MSTKSIZE, unicon $* : $(echo "$unicon_output" | tr '\n' ' ' | head -c 200)"
        sleep 2
    done
}
compile_status=0
link_status="not run"
compile_failed=0
for part in "${parts[@]}"; do
    # -u here too: unicon -c marks the undeclared identifiers that the link reports (without it the link is silent)
    run_unicon -u -c "$part"
    if [ "$unicon_status" != "0" ] || [ -n "$(echo "$unicon_output" | tr -d '[:space:]')" ]; then
        echo "$unicon_output" | head -100
        compile_status=$unicon_status
        compile_failed=1
        errors=$((errors + 1 + $(echo "$unicon_output" | grep -c -E ' # |error')))
    fi
done
if [ "$compile_failed" = "0" ]; then
    units=()
    for part in "${parts[@]}"; do
        units+=("${part%.icn}.u")
    done
    # -o jrun.bat: the link writes an icode file (a batch header, no executable) that iconx.exe runs; any output (an
    # undeclared identifier warning, an unresolved reference, an inconsistent redeclaration) is an error
    run_unicon -u -o jrun.bat "${units[@]}"
    link_output="$unicon_output"
    link_status=$unicon_status
    if [ "$link_status" != "0" ] || [ -n "$(echo "$link_output" | tr -d '[:space:]')" ]; then
        echo "$link_output" | head -200
        errors=$((errors + 1 + $(echo "$link_output" | grep -c -E 'undeclared identifier|cannot resolve reference|redeclaration')))
    fi
fi
# The run: every static initializer (Tier 3). A Unicon run-time error (exit 1 with "Run-time error N"), a timeout or a
# missing count line fails the module; every reported and reset Java exception is printed
run_status="not run"
if [ "$errors" = "0" ] && [ -f jrun.bat ]; then
    timeout "${UNICON_RUN_TIMEOUT:-1200}" "$(dirname "$compiler")/iconx.exe" jrun.bat < /dev/null > "$object_dir/run.out" 2>&1
    run_status=$?
    tr -d '\r' < "$object_dir/run.out" | grep -a -E '^Unicon static initializer .* left exception ' || true
    count_line="$(tr -d '\r' < "$object_dir/run.out" | grep -a -E '^Unicon static initializers run: [0-9]+ \([0-9]+ left an exception\)$' | tail -1)"
    if [ "$run_status" != "0" ] || [ -z "$count_line" ]; then
        tr -d '\r' < "$object_dir/run.out" | grep -a -v -E '^Unicon static initializer .* left exception ' | tail -40
        [ -z "$count_line" ] && echo "Unicon static initializers count line missing (run exit $run_status)"
        errors=$((errors + 1))
    else
        echo "$count_line"
    fi
fi
# A class no file of the program defines (an optional dependency of a dependency or a Java library class the runtime
# does not have), a member the program does not have or a call with a wrong argument count: the module fails so the
# dependency is added or the converter fixed
findings="$(echo "$generated" | grep -c -E '^Unicon (missing class|unresolved|arity):')"
errors=$((errors + findings))
if [ "$errors" = "0" ]; then
    echo "Unicon checked: $artifact (${#parts[@]} parts, $crash_retries crash retries)"
    exit 0
fi
echo "Unicon errors: $errors (findings $findings, unicon -c exit $compile_status, link exit $link_status, run exit $run_status, $crash_retries crash retries)"
echo "Unicon build failed: $artifact" >&2
if [ "$fail_on_error" = "true" ]; then
    exit 1
fi
exit 0
