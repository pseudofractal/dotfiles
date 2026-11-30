#!/usr/bin/env fish
# Behavior tests for the `template` command. Run: fish tests/template.fish
# Uses a scratch XDG_DATA_HOME and git identity, so nothing in $HOME is touched.

set -l repo (path resolve (status dirname)/..)
set -l scratch (mktemp -d)
set -gx XDG_DATA_HOME $scratch/data
set -gx GIT_CONFIG_GLOBAL $scratch/gitconfig
mkdir -p $XDG_DATA_HOME
ln -s $repo/templates $XDG_DATA_HOME/templates
set -l tricky_name 'A & B | C \\ D'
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

# Every template renders without leftover placeholders.
for entry in (__template_entries)
    set -l id (string split -m1 '|' -- $entry)[1]
    set -l kind (string split '|' -- $entry)[2]
    set -l target out-$id
    test "$kind" = file; and set target out-$id.txt
    template $quiet $id $target </dev/null >/dev/null 2>&1
    expect $status "renders $id"
    not grep -rqF '{{' -- $target
    expect $status "no placeholders left in $id"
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

# Special characters in values survive substitution.
grep -qF "authors = [\"$tricky_name <a@example.com>\"]" my-pkg/Project.toml
expect $status "ampersand, pipe, and backslash in author"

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

# Existing targets are left alone.
mkdir keep; echo precious >keep/file
template $quiet rust keep </dev/null >/dev/null 2>&1
test $status -ne 0; and test (cat keep/file) = precious; and test (count (ls -A keep)) -eq 1
expect $status "existing non-empty target untouched"

# An empty directory is filled in place, named after the directory.
mkdir inplace; cd inplace
template $quiet rust . </dev/null >/dev/null 2>&1
grep -q '^name = "inplace"' Cargo.toml
expect $status "fills empty directory"
cd $work

# Git: new repo outside one, intent-to-add inside one.
template --no-setup --no-cd flake gitted </dev/null >/dev/null 2>&1
git -C gitted ls-files --error-unmatch flake.nix >/dev/null 2>&1
expect $status "git init stages files outside a repository"
mkdir outer; git -C outer init -q
begin
    cd outer
    template --no-setup --no-cd flake inner </dev/null >/dev/null 2>&1
    cd $work
end
git -C outer ls-files --error-unmatch inner/flake.nix >/dev/null 2>&1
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
