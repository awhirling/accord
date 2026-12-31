# The pack and loose decoders use 1 MiB buffers. Generate the same readers
# with 8 KiB buffers for small objects, including their base objects.
# Input is compact Apace with one blank line between definitions.
BEGIN {
    RS = ""
    ORS = "\n\n"
    short["obj_load_large"] = "@3fb744e8c0fe4b16a2453c095e675d42"
    short["obj_read_payload"] = "@f073b091aade4b3daafaa47f84e71545"
    short["pk_failed"] = "@42a22d607eb748e1b4b7e89aba67a110"
    short["pk_load"] = "@11b82838b5354d59975dc425b561cf47"
    short["pk_search"] = "@e91afb88d7cc4cffaddb36df10b8357a"
    short["pk_chain"] = "@226e0a045ecc46fd93c9df058679599b"
    short["pk_step"] = "@0d94b326f23f4e3bb263f340fec03cd8"
    short["pk_slice"] = "@cd75779ced6a473f821ad4b2a88c24d4"
    short["pd_decode"] = "@715c1ad600e94dd1a2089a0cf84912b9"
    short["pd_instruction"] = "@453bb534984844feb67839fd9dae13d8"
    short["pd_read24"] = "@4fca444e8fc44c23b82f9357f8b85850"
    short["ad_load"] = "@33aed7457d9941c6921bf84445a1c435"
    short["ad_file"] = "@f18cea2d4eca4bf7a35e6663b31e850f"
    short["ad_decode"] = "@529a9dcd65354ff79592bf89d2d2a972"
    short["ad_matches"] = "@f2e6452014ce4ec984a0c0c93e61dbe7"
    short["mb_store"] = "@12f8258fba8a104ea21e5b4ee3a1ea3f"
    short["mb_load"] = "@c1025ffca1f80bc8a902d890116f5631"
    # Reuse short text, slice and object-key helpers.
    bind["@f36ab4ce7b0f0a963bf7c8e7026ed1a4"] = "@a89e9e341471354c73295f5c60013026"
    bind["@cc7d741841c348e52cc650a73d705cea"] = "@a916201d98fd1fa1cd31c4e836642709"
    bind["@a95cb8718890930252ccf1886a847893"] = "@6465e3730a692dfbf7ab885badf936c9"
}
{
    name = substr($4, 1, length($4)-1)
    if (name in short) {
        bind[$2] = short[name]
        seen[name]++
        source[++count] = $0
    }
}
END {
    for (name in short) {
        if (seen[name] != 1) {
            print "Expected one definition of " name > "/dev/stderr"
            exit 1
        }
    }
    for (i = 1; i <= count; i++) {
        body = source[i]
        sub(/\(label /, "(label short_", body)
        gsub(/ 1048576\)/, " 8192)", body)
        gsub(/ 1048576 /, " 8192 ", body)
        for (id in bind) gsub(id, bind[id], body)
        print body
    }
}
