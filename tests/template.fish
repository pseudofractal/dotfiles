#!/usr/bin/env fish
# Behavior tests for the `template` command. Run: fish tests/template.fish
# Uses a scratch XDG_DATA_HOME and git identity, so nothing in $HOME is touched.

set -l repo (path resolve (status dirname)/..)
set -l scratch (mktemp -d)
set -l user_config_home $XDG_CONFIG_HOME
set -l user_git_config $GIT_CONFIG_GLOBAL
set -gx XDG_DATA_HOME $scratch/data
set -gx GIT_CONFIG_GLOBAL $scratch/gitconfig
# Setup runs in a child fish, which would otherwise load the user's config and move
# its PATH entries ahead of the fake direnv used below.
set -gx XDG_CONFIG_HOME $scratch/config
mkdir -p $XDG_DATA_HOME $XDG_CONFIG_HOME
ln -s $repo/templates $XDG_DATA_HOME/templates
set -l tricky_name 'A & B | C \ D "E"'
git config --file $GIT_CONFIG_GLOBAL user.name $tricky_name
git config --file $GIT_CONFIG_GLOBAL user.email 'a@example.com'
set fish_function_path $repo/modules/core/fish/functions $fish_function_path

set -g failures 0
function expect --argument-names result label
    if test "$result" = 0
        echo "ok   $label"
    else
        echo "FAIL $label"
        set failures (math $failures + 1)
    end
end

set -l quiet --no-setup --no-git --no-cd
set -l work $scratch/work
mkdir -p $work
cd $work

# Every template renders without leftover placeholders, in contents or names.
for entry in (__template_entries)
    set -l id (string split -m1 '|' -- $entry)[1]
    set -l kind (string split '|' -- $entry)[2]
    set -l target out-$id
    test "$kind" = file; and set target out-$id.txt
    template $quiet $id $target </dev/null >/dev/null 2>&1
    expect $status "renders $id"
    not grep -rqF '{{' -- $target
    expect $status "no placeholders left in $id"
    set -l leftover_names (find $target -name '*{{*')
    test (count $leftover_names) -eq 0
    expect $status "no placeholders left in file names of $id"
end

# Names are derived from the target.
template $quiet python-uv "My App" </dev/null >/dev/null 2>&1
test -f "My App/src/my_app/__init__.py"
expect $status "module directory from name with a space"
grep -q '^name = "my-app"' "My App/pyproject.toml"
expect $status "slug from name with a space"
template $quiet julia my-pkg </dev/null >/dev/null 2>&1
test -f my-pkg/src/MyPkg.jl
expect $status "camel-case Julia module file"

# Author and email are escaped as TOML and Typst string literals.
grep -qxF 'authors = ["A & B | C \\\\ D \"E\" <a@example.com>"]' my-pkg/Project.toml
expect $status "author escaped in Project.toml"
template $quiet typst notes.typ </dev/null >/dev/null 2>&1
grep -qxF '#set document(title: "Notes", author: "A & B | C \\\\ D \"E\"")' notes.typ
expect $status "author escaped in Typst"

# Quotes in the title are escaped in contents, so the generated syntax stays valid.
template $quiet typst 'My "Quoted" Notes.typ' </dev/null >/dev/null 2>&1
grep -qxF '#set document(title: "My \"Quoted\" Notes", author: "A & B | C \\\\ D \"E\"")' 'My "Quoted" Notes.typ'
expect $status "quotes in the title are escaped in Typst"
template $quiet nix-module 'say "hi".nix' </dev/null >/dev/null 2>&1
grep -qF 'mkEnableOption "Say \"hi\""' 'say "hi".nix'
expect $status "quotes in the title are escaped in Nix"

# Without git user.email the later placeholders keep their own values.
set -l global_config $GIT_CONFIG_GLOBAL
set -l no_email_config $scratch/gitconfig-no-email
git config --file $no_email_config user.name 'Ann Lee'
set -gx GIT_CONFIG_GLOBAL $no_email_config
template $quiet julia no-email-pkg </dev/null >/dev/null 2>&1
set -l no_email_status $status
set -gx GIT_CONFIG_GLOBAL $global_config
test $no_email_status -eq 0
expect $status "julia renders without user.email"
grep -qxF 'name = "NoEmailPkg"' no-email-pkg/Project.toml
expect $status "name is correct without user.email"
grep -qxE 'uuid = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"' no-email-pkg/Project.toml
expect $status "uuid is filled without user.email"
grep -qxF 'authors = ["Ann Lee <>"]' no-email-pkg/Project.toml
expect $status "empty email stays inside the angle brackets"

# Generated syntax stays valid for names that start with a digit.
template $quiet rust 2fast </dev/null >/dev/null 2>&1
grep -qxF 'name = "_2fast"' 2fast/Cargo.toml
expect $status "Cargo package name does not start with a digit"
template $quiet nix-module 2mod.nix </dev/null >/dev/null 2>&1
grep -qF 'options._2mod = {' 2mod.nix
expect $status "Nix option path uses the module identifier"
template $quiet flake "My Flake" </dev/null >/dev/null 2>&1
grep -qxF '  description = "my-flake";' 'My Flake/flake.nix'
expect $status "flake description is a safe slug"

# Unique id prefixes resolve; unknown ids fail without writing.
template $quiet pyth prefixed </dev/null >/dev/null 2>&1
test -f prefixed/pyproject.toml
expect $status "unique prefix selects python-uv"
template $quiet nonsense nothing-here </dev/null >/dev/null 2>&1
test $status -ne 0; and not test -e nothing-here
expect $status "unknown template fails and writes nothing"

# Dry run writes nothing, not even staging directories.
template --dry-run rust preview </dev/null >/dev/null 2>&1
not test -e preview
expect $status "dry run creates nothing"

# Existing targets are left alone, and the hint matches the template kind.
mkdir keep
echo precious >keep/file
template $quiet rust keep </dev/null >/dev/null 2>&1
test $status -ne 0; and test (cat keep/file) = precious; and test (count (ls -A keep)) -eq 1
expect $status "existing non-empty target untouched"
touch taken.typ
template $quiet typst taken.typ </dev/null >$scratch/taken.log 2>&1
test $status -eq 1; and grep -qF 'Pick another name.' $scratch/taken.log; and not grep -qF 'empty directory' $scratch/taken.log
expect $status "existing file target hint does not mention empty directories"
mkdir empty-for-file
template $quiet typst empty-for-file </dev/null >/dev/null 2>&1
test $status -eq 1
expect $status "file template rejects an empty directory"

# An empty directory is filled in place, named after the directory.
mkdir inplace
cd inplace
template $quiet rust . </dev/null >/dev/null 2>&1
grep -q '^name = "inplace"' Cargo.toml
expect $status "fills empty directory"
cd $work

# A real failure while filling an empty directory leaves it empty.
mkdir locked
chmod 555 locked
template $quiet rust locked </dev/null >$scratch/locked.log 2>&1
set -l locked_status $status
chmod 755 locked
test $locked_status -ne 0
expect $status "filling a read-only empty directory fails"
test (count (command ls -A locked)) -eq 0
expect $status "failed fill leaves the directory empty"

# The fill helper leaves a directory that is no longer empty alone.
functions -q __template_fill_empty
expect $status "fill helper is defined"
set -l fill_stage $scratch/fill-stage
set -l fill_target $scratch/fill-target
mkdir $fill_stage $fill_target
printf 'first\n' >$fill_stage/a-first.txt
printf 'last\n' >$fill_stage/z-fail-me.txt
printf 'mine\n' >$fill_target/keep.txt
__template_fill_empty $fill_stage $fill_target 2>/dev/null
set -l busy_status $status
test $busy_status -ne 0; and test -f $fill_target/keep.txt; and test -f $fill_stage/a-first.txt
expect $status "a directory that is no longer empty is left alone"
command rm $fill_target/keep.txt

# Moves made before a later failure are undone, so the directory is empty again.
function mv
    string match -q '*fail-me*' -- $argv; and return 1
    command mv $argv
end
__template_fill_empty $fill_stage $fill_target 2>/dev/null
set -l partial_status $status
functions -e mv
test $partial_status -ne 0
expect $status "a later failed move makes the fill fail"
test (count (command ls -A $fill_target)) -eq 0
expect $status "moves made before the failure are undone"

# Printed cd commands quote the path.
template $quiet julia "odd name" </dev/null >$scratch/odd-name.log 2>&1
grep -qxE "Next: cd ('odd name'|odd\\\\ name)" $scratch/odd-name.log
expect $status "printed cd path is quoted"

# Setup hooks: a failing direnv exec makes the command fail, and the retry is quoted.
set -l fake_bin $scratch/fake-bin
mkdir -p $fake_bin
printf '%s\n' '#!/bin/sh' '[ "$1" = exec ] && exit 3' 'exit 0' >$fake_bin/direnv
chmod +x $fake_bin/direnv
set -l original_path $PATH
set -gx PATH $fake_bin $original_path
template --no-git --no-cd python-uv "retry me" </dev/null >$scratch/setup-fail.log 2>&1
set -l setup_fail_status $status
test $setup_fail_status -ne 0
expect $status "failing uv sync makes template exit non-zero"
test -f "retry me/pyproject.toml"
expect $status "project is kept when setup fails"
grep -qE "Retry with: cd ('retry me'|retry\\\\ me);" $scratch/setup-fail.log
expect $status "retry command quotes the path"

printf '%s\n' '#!/bin/sh' 'exit 0' >$fake_bin/direnv
template --no-git --no-cd julia setup-ok </dev/null >/dev/null 2>&1
expect $status "successful setup exits zero"
set -gx PATH $original_path

# Without direnv, setup says how to run in the Nix shell and fails.
for template_id in python-uv julia
    set -l setup_file $repo/templates/$template_id/setup.fish
    set -l no_direnv_output (fish --no-config -c 'set -gx PATH /nonexistent; cd $argv[1]; source $argv[2]' $work $setup_file 2>&1)
    set -l no_direnv_status $status
    test $no_direnv_status -ne 0
    expect $status "$template_id setup without direnv fails"
    string match -q '*nix develop -c*' -- $no_direnv_output
    expect $status "$template_id setup without direnv names the Nix command"
end

# A real rename collision (a non-empty directory already has the new name) fails with the reason.
set -l collide_data $scratch/collide-data
mkdir -p $collide_data
cp -R $repo/templates $collide_data/templates
mkdir -p "$collide_data/templates/collide/{{camel}}" $collide_data/templates/collide/Thing
printf 'inner\n' >"$collide_data/templates/collide/{{camel}}/inner.txt"
printf 'other\n' >$collide_data/templates/collide/Thing/other.txt
printf 'collide|project|collide|Rename collision test\n' >>$collide_data/templates/manifest.tsv
set -l data_home $XDG_DATA_HOME
set -gx XDG_DATA_HOME $collide_data
template $quiet collide thing >$scratch/collide.log 2>&1
set -l collide_status $status
set -gx XDG_DATA_HOME $data_home
test $collide_status -ne 0
expect $status "rename collision exits non-zero"
grep -qF 'cannot rename {{camel}} to Thing; Thing already exists' $scratch/collide.log
expect $status "rename collision reports the clash"
not test -e thing
expect $status "rename collision writes nothing"

# A staging directory that cannot be removed after a successful move is reported, not fatal.
set -l failing_bin $scratch/failing-bin
mkdir -p $failing_bin
printf '%s\n' '#!/bin/sh' 'exit 1' >$failing_bin/rmdir
chmod +x $failing_bin/rmdir
set -gx PATH $failing_bin $original_path
template $quiet typst rmdir-fails.typ </dev/null >$scratch/rmdir.log 2>&1
set -l rmdir_status $status
set -gx PATH $original_path
test $rmdir_status -eq 0; and test -f rmdir-fails.typ
expect $status "successful move is not failed by cleanup"
grep -qF 'could not remove the staging directory' $scratch/rmdir.log
expect $status "cleanup failure is reported"
for leftover in (find $work -maxdepth 1 -name '.template-*')
    command rmdir $leftover
end

# Unknown placeholders are left as-is and reported, in contents and in file names.
set -l data_home $XDG_DATA_HOME
set -l odd_data $scratch/odd-data
mkdir -p $odd_data
cp -R $repo/templates $odd_data/templates
mkdir $odd_data/templates/oddity
printf 'value {{nope}} and {{v2}} from {{name}}\n' >"$odd_data/templates/oddity/{{mystery}}.txt"
printf 'oddity|project|oddity|Placeholder test\n' >>$odd_data/templates/manifest.tsv
set -gx XDG_DATA_HOME $odd_data
template $quiet oddity odd-out </dev/null >$scratch/odd.log 2>&1
set -l odd_status $status
set -gx XDG_DATA_HOME $data_home
test $odd_status -eq 0
expect $status "unknown placeholders do not fail the run"
grep -qF '{{nope}}' $scratch/odd.log; and grep -qF '{{v2}}' $scratch/odd.log; and grep -qF '{{mystery}}.txt' $scratch/odd.log
expect $status "unknown placeholders are reported in contents and names"
grep -qxF 'value {{nope}} and {{v2}} from odd-out' 'odd-out/{{mystery}}.txt'
expect $status "unknown placeholders are left as-is"

# Dotfile aliases and wrappers do not change the external commands template runs.
function rm
    return 99
end
function rmdir
    return 99
end
function cat
    return 99
end
function git
    return 99
end
template --no-setup --no-cd flake aliased </dev/null >/dev/null 2>&1
set -l alias_status $status
functions -e rm rmdir cat git
test $alias_status -eq 0
expect $status "template ignores rm, rmdir, cat, and git functions"
command git -C aliased ls-files --error-unmatch flake.nix >/dev/null 2>&1
expect $status "git setup uses the real git"

# Existing targets are left alone.
template $quiet rust keep </dev/null >/dev/null 2>&1
test $status -ne 0; and test (count (ls -A keep)) -eq 1
expect $status "existing target still untouched"

# Git: new repo outside one, intent-to-add inside one.
template --no-setup --no-cd flake gitted </dev/null >/dev/null 2>&1
command git -C gitted ls-files --error-unmatch flake.nix >/dev/null 2>&1
expect $status "git init stages files outside a repository"
mkdir outer
command git -C outer init -q
begin
    cd outer
    template --no-setup --no-cd flake inner </dev/null >/dev/null 2>&1
    cd $work
end
command git -C outer ls-files --error-unmatch inner/flake.nix >/dev/null 2>&1
expect $status "intent-to-add inside an existing repository"

# Failed or finished runs leave no staging directories.
test (count (find $work -name '.template-*')) -eq 0
expect $status "no staging directories left behind"

# Too many arguments is a usage error.
template rust a b c </dev/null >/dev/null 2>&1
test $status -eq 2
expect $status "extra argument is a usage error"

# Opt-in: build the generated projects in their Nix dev shells (needs Nix and network).
if set -q TEMPLATE_BUILD_CHECKS
    # Nix reads the user's config, which the scratch setup above hides.
    set -gx XDG_CONFIG_HOME $user_config_home
    set -gx GIT_CONFIG_GLOBAL $user_git_config
    set -l build_dir $work/built
    mkdir -p $build_dir
    cd $build_dir

    template --no-setup --no-git --no-cd rust built-rust </dev/null >/dev/null 2>&1
    pushd built-rust
    nix develop -c cargo run --quiet >$build_dir/rust.log 2>&1
    set -l rust_status $status
    popd
    test $rust_status -eq 0; and grep -qF 'Hello from built-rust!' $build_dir/rust.log
    expect $status "generated Rust project runs in its dev shell"

    template --no-setup --no-git --no-cd rust 2fast </dev/null >/dev/null 2>&1
    pushd 2fast
    nix develop -c cargo run --quiet >$build_dir/rust-digit.log 2>&1
    set -l digit_status $status
    popd
    test $digit_status -eq 0
    expect $status "generated Rust project with a digit-leading name builds"

    template --no-setup --no-git --no-cd python-uv built-py </dev/null >/dev/null 2>&1
    pushd built-py
    nix develop -c uv run pytest -q >$build_dir/py.log 2>&1
    set -l py_status $status
    popd
    test $py_status -eq 0
    expect $status "generated python-uv project passes its tests in its dev shell"

    template --no-setup --no-git --no-cd julia built-jl </dev/null >/dev/null 2>&1
    pushd built-jl
    nix develop -c julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()' >$build_dir/jl.log 2>&1
    set -l jl_status $status
    popd
    test $jl_status -eq 0
    expect $status "generated Julia package passes its tests in its dev shell"

    template --no-setup --no-git --no-cd nix-module 'say "hi".nix' </dev/null >/dev/null 2>&1
    nix-instantiate --parse 'say "hi".nix' >/dev/null 2>&1
    expect $status "generated Nix module with quotes parses"
    template --no-setup --no-git --no-cd flake built-flake </dev/null >/dev/null 2>&1
    nix-instantiate --parse built-flake/flake.nix >/dev/null 2>&1
    expect $status "generated flake parses"
    cd $work
else
    echo "skip build checks; set TEMPLATE_BUILD_CHECKS=1 to build the generated projects"
end

rm -rf $scratch
if test $failures -gt 0
    echo "$failures failure(s)"
    exit 1
end
echo "all passed"
