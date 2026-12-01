#!/usr/bin/env fish
# Behavior tests for the `template` command. Run: fish tests/template.fish
# Uses a scratch XDG_DATA_HOME and git identity, so nothing in $HOME is touched.

set -l repo (path resolve (status dirname)/..)
set -l scratch (mktemp -d)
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

# A failed rename stops the run and leaves no project behind.
function mv
    string match -q '*{{*' -- $argv; and return 1
    command mv $argv
end
template $quiet julia rename-fails </dev/null >/dev/null 2>&1
set -l rename_status $status
functions -e mv
test $rename_status -ne 0; and not test -e rename-fails
expect $status "failed rename is reported and writes nothing"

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

rm -rf $scratch
if test $failures -gt 0
    echo "$failures failure(s)"
    exit 1
end
echo "all passed"
