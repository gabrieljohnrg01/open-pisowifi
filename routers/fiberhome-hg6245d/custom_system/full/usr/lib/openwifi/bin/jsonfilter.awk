# Parse JSON and evaluate the dotted member/array-index subset used by OpenPisoWiFi.
function fail() { failed = 1; exit 1 }
function skip_space() { while (substr(doc, pos, 1) ~ /[ \t\r\n]/ && pos <= length(doc)) pos++ }
function hex4(    i,c,n) {
    n = 0
    for (i=0; i<4; i++) {
        c = index("0123456789abcdef", tolower(substr(doc,pos++,1))) - 1
        if (c < 0 || pos > length(doc)+1) fail()
        n = n*16+c
    }
    return n
}
function utf8(n) {
    if (n == 0) fail() # Shell variables cannot represent NUL.
    if (n < 128) return sprintf("%c",n)
    if (n < 2048) return sprintf("%c%c",192+int(n/64),128+n%64)
    if (n < 65536) return sprintf("%c%c%c",224+int(n/4096),128+int(n/64)%64,128+n%64)
    return sprintf("%c%c%c%c",240+int(n/262144),128+int(n/4096)%64,128+int(n/64)%64,128+n%64)
}
function string_value(    result,c,n,low) {
    if (substr(doc,pos++,1) != "\"") fail()
    while (pos <= length(doc)) {
        c=substr(doc,pos++,1)
        if (c == "\"") return result
        if (c ~ /[[:cntrl:]]/) fail()
        if (c != "\\") { result=result c; continue }
        c=substr(doc,pos++,1)
        if (c == "\"" || c == "\\" || c == "/") result=result c
        else if (c == "b") result=result "\b"
        else if (c == "f") result=result "\f"
        else if (c == "n") result=result "\n"
        else if (c == "r") result=result "\r"
        else if (c == "t") result=result "\t"
        else if (c == "u") {
            n=hex4()
            if (n >= 55296 && n <= 56319) {
                if (substr(doc,pos,2) != "\\u") fail()
                pos+=2; low=hex4()
                if (low < 56320 || low > 57343) fail()
                n=65536+(n-55296)*1024+low-56320
            } else if (n >= 56320 && n <= 57343) fail()
            result=result utf8(n)
        } else fail()
    }
    fail()
}
function value(depth,    id,start,c,key,child,idx,token,key_start,member_count) {
    if (depth > 32 || nodes >= 8192) fail()
    skip_space(); start=pos; id=++nodes; c=substr(doc,pos,1)
    if (c == "\"") { kind[id]="string"; decoded[id]=string_value() }
    else if (c == "{" || c == "[") {
        kind[id]=(c=="{" ? "object" : "array"); pos++; skip_space(); idx=0
        if (substr(doc,pos,1) != (c=="{" ? "}" : "]")) {
            while (1) {
                if (c=="{") {
                    key_start=pos; key=string_value(); key_text[id,key]=substr(doc,key_start,pos-key_start); skip_space()
                    if (substr(doc,pos++,1)!=":") fail()
                } else key=idx++
                if ((id SUBSEP key) in children) fail()
                child=value(depth+1); children[id,key]=child
                member_key[id,++member_count]=key
                skip_space()
                if (substr(doc,pos,1)==(c=="{" ? "}" : "]")) break
                if (substr(doc,pos++,1)!=",") fail()
                skip_space()
            }
        }
        pos++; member_count_by_id[id]=member_count
    } else {
        token=substr(doc,pos)
        if (match(token,/^(true|false|null)/)) { pos+=RLENGTH; kind[id]="literal" }
        else if (match(token,/^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/)) { pos+=RLENGTH; kind[id]="number" }
        else fail()
    }
    raw[id]=substr(doc,start,pos-start)
    return id
}
function parse_document(    id) {
    pos=1; id=value(0); skip_space(); if (pos<=length(doc)) fail()
    documents[++document_count]=id; doc=""
    return id
}
function same_json(a,b,    i,key,left,right) {
    if (kind[a]!=kind[b]) return 0
    if (kind[a]=="string") return decoded[a]==decoded[b]
    if (kind[a]!="object" && kind[a]!="array") return raw[a]==raw[b]
    if (member_count_by_id[a]!=member_count_by_id[b]) return 0
    for(i=1;i<=member_count_by_id[a];i++) {
        key=member_key[a,i]
        if (!((b SUBSEP key) in children)) return 0
        if (!same_json(children[a,key],children[b,key])) return 0
    }
    return 1
}
function emit_member(key,value) {
    printf "%s  %s: %s", separator,key,raw[value]
    separator=",\n"
}
function merge_defaults(    old,new,current,i,key,selected,before,after) {
    if (document_count!=3) fail()
    old=documents[1]; new=documents[2]; current=documents[3]
    if (kind[old]!="object" || kind[new]!="object" || kind[current]!="object") fail()
    printf "{\n"; separator=""
    for(i=1;i<=member_count_by_id[current];i++) {
        key=member_key[current,i];selected=children[current,key]
        if ((new SUBSEP key) in children) {
            after=children[new,key]; before=((old SUBSEP key) in children) ? children[old,key] : 0
            # An automatic password placeholder should preserve an already generated credential.
            if (!(key=="admin_password" && kind[after]=="string" && decoded[after]=="__ADMIN_PASSWORD__") &&
                (!before || !same_json(before,after))) selected=after
        }
        emit_member(key_text[current,key],selected)
    }
    for(i=1;i<=member_count_by_id[new];i++) {
        key=member_key[new,i]
        if (!((current SUBSEP key) in children)) emit_member(key_text[new,key],children[new,key])
    }
    printf "\n}\n"
}
FNR==1 && NR>1 {
    if (ENVIRON["OPENWIFI_JSON_MERGE"]!="1") fail()
    parse_document()
}
{
    if (length(doc)+length($0)>1048576) fail()
    doc=doc $0 "\n"
}
END {
    if (failed) exit 1
    root=parse_document()
    if (ENVIRON["OPENWIFI_JSON_MERGE"]=="1") { merge_defaults(); exit }
    query=ENVIRON["OPENWIFI_JSON_QUERY"]
    if (substr(query,1,1)!="@") fail()
    query=substr(query,2); id=root
    while (length(query)) {
        if (match(query,/^\.[A-Za-z_][A-Za-z0-9_-]*/)) {
            if (kind[id]!="object") exit 1
            key=substr(query,2,RLENGTH-1)
        } else if (match(query,/^\[[0-9]+\]/)) {
            if (kind[id]!="array") exit 1
            key=substr(query,2,RLENGTH-2)+0
        } else fail()
        query=substr(query,RLENGTH+1)
        if (!((id SUBSEP key) in children)) exit 1
        id=children[id,key]
    }
    if (kind[id]=="string") print decoded[id]
    else if (raw[id]!="null") print raw[id]
}
