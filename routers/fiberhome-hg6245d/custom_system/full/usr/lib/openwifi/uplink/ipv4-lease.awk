# Validate a DHCP IPv4 lease and return the prefix length if it does not overlap LAN.
function address(s,    parts,n,i,v) {
    n=split(s,parts,"."); if(n!=4) return -1
    v=0
    for(i=1;i<=4;i++) {
        if(parts[i]!~/^[0-9]+$/ || length(parts[i])>3 || parts[i]+0>255) return -1
        v=v*256+parts[i]
    }
    return v
}
function block_size(p) { return 2^(32-p) }
function network(v,p) { return int(v/block_size(p))*block_size(p) }
BEGIN {
    ipn=address(ip); maskn=address(mask); gwn=address(gateway)
    if(ipn<16777216 || ipn>=3758096384 || gwn<16777216 || gwn>=3758096384 || int(ipn/16777216)==127 || int(gwn/16777216)==127 || ipn==gwn) exit 1
    prefix=-1
    for(i=1;i<=30;i++) if(maskn==4294967296-block_size(i)) prefix=i
    if(prefix<0) exit 1
    first=network(ipn,prefix); last=first+block_size(prefix)-1
    if(ipn==first || ipn==last || gwn<=first || gwn>=last) exit 1
    count=split(lan,subnets,/ +/); if(count<1) exit 1
    for(i=1;i<=count;i++) {
        if(split(subnets[i],fields,"/")!=2 || fields[2]!~/^[0-9]+$/ || fields[2]>32) exit 1
        lann=address(fields[1]); if(lann<0) exit 1
        lanfirst=network(lann,fields[2]); lanlast=lanfirst+block_size(fields[2])-1
        if(first<=lanlast && lanfirst<=last) exit 1
    }
    print prefix
}
