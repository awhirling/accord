# Source in an empty directory with ac set to the absolute executable path.
# Make a packed history with one sealed page and two distinct revisions.
mkdir tree db
project=$("$ac" id)
author=$("$ac" id)
catalog=objects/.checkpoints-$project/catalog
empty=$("$ac" snapshot db tree)
save() {
    "$ac" checkpoint "$1" "$project" "$2" --parent "$3" --author "$author" --event "$(printf '@%032d' "$4")"
}
save db "$empty" none 1 > first
root=$(tail -1 "db/$catalog")
save db "$empty" "$root" 2 > second

# Fill one page from a real receipt without replaying 2,048 prefixes.
tail -n +2 "db/$catalog" > rows
"$ac" get db "$(tail -1 rows)" > template
awk '{
    for (i=3; i<=2048; i++) {
        file=sprintf("row-%04d",i)
        row=$0
        if (!sub(/event @[a-f0-9]+/,sprintf("event @%032d",i),row)) exit 1
        print row >file
        close(file)
    }
}' template
if command -v sha256sum >/dev/null; then sha256sum row-* > hashes
else shasum -a 256 row-* > hashes; fi
awk '{
    if ((getline line < $2)!=1) exit 1
    key=length(line)+1 " h" $1
    file="db/objects/" key
    print line >file
    close(file)
    print key
}' hashes >> rows
find db/objects -type f -name '[0-9]*' -exec chmod 400 {} +
{ "$ac" key rows; cat rows; } > page
sealed=$("$ac" key page)
chmod 400 page
mv -f page "db/$catalog"
printf 'new\n' > tree/file
snap=$("$ac" snapshot db tree --file file)
save db "$snap" "$root" 2049 > tail
head=$(tail -1 "db/$catalog")
test "$(sed -n '3p' "db/$catalog")" = "$sealed"
"$ac" log db "$project" > expected-log
test "$(wc -l < expected-log)" -eq 2
printf '%s\n' "$head" > expected-head
"$ac" compact db packed
