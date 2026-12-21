"""Independent Linux attestation checks; authenticity remains a human decision."""
import re
from urllib.parse import urlsplit
HASH = re.compile(r"[0-9a-f]{64}")
SHA = re.compile(r"[0-9a-f]{40}")

def validate_review(entry, expected, builder, reviewer, designation):
    review = entry.get("review")
    fields = {"binding","builder","reviewer","designation","mode","workspace","tools","fixtures","retention","case_notes"}
    if not isinstance(review,dict) or set(review)!=fields:
        raise ValueError("Complete independent Linux review required.")
    if not builder or not reviewer or builder.strip().casefold()==reviewer.strip().casefold():
        raise ValueError("Distinct builder and observing reviewer required.")
    if (review["builder"]!=builder or review["reviewer"]!=reviewer
            or not designation or review["designation"]!=designation):
        raise ValueError("Owner-designated reviewer binding mismatch.")
    if review["mode"] not in ("personally-ran","actively-observed"):
        raise ValueError("Reviewer must personally run or actively observe.")
    keys={"candidate_sha","candidate_tree","main_sha","merge_sha","merge_tree"}
    if (set(expected)!=keys or any(not isinstance(v,str) or not SHA.fullmatch(v) for v in expected.values())
            or review["binding"]!=expected):
        raise ValueError("Candidate/main/merge preview binding mismatch.")
    if not isinstance(review["workspace"],str) or not review["workspace"].strip():
        raise ValueError("Approved workspace identity required.")
    tools=review["tools"]
    if not isinstance(tools,dict) or set(tools)!={"Exact","Bun","Node","Swift","Chrome"}:
        raise ValueError("Complete structured tool records required.")
    if tools["Exact"]!="26396c4acb2ac22328b0f72f84af28f460e73c75":
        raise ValueError("Exact pin mismatch.")
    for name in ("Bun","Node","Swift","Chrome"):
        record=tools[name]
        if (not isinstance(record,dict) or set(record)!={"version","sha256"}
                or not isinstance(record["version"],str) or not record["version"].strip()
                or not isinstance(record["sha256"],str) or not HASH.fullmatch(record["sha256"])):
            raise ValueError("Tool version and executable SHA256 required.")
    if tools["Bun"]["version"]!="1.4.2" or tools["Node"]["version"]!="24.22.3" or tools["Swift"]["version"] not in ("6.1.2","6.2.3"):
        raise ValueError("Unapproved tool version.")
    fixtures=review["fixtures"]
    required={"harness","seed","adapter"} | ({"Point"} if tools["Swift"]["version"]=="6.1.2" else set())
    if not isinstance(fixtures,dict) or set(fixtures)!=required or any(not isinstance(v,str) or not HASH.fullmatch(v) for v in fixtures.values()):
        raise ValueError("Explicit fixture SHA256 identities required.")
    if "Point" in fixtures and fixtures["Point"]!="cb439fdd11aa4b4f43d20ee7a3c90cd4358c1c406fca4d80ae7260929c20dacf":
        raise ValueError("Point fixture mismatch.")
    notes=review["case_notes"]
    if not isinstance(notes,dict) or set(notes)!=set(entry["assertions"]) or any(not isinstance(v,dict) or set(v)!={"expected","actual"} or any(not isinstance(text,str) or not text.strip() for text in v.values()) for v in notes.values()):
        raise ValueError("Expected/actual case notes required for every assertion.")
    retained=review["retention"]
    if not isinstance(retained,list) or len(retained)!=len(entry["artifacts"]):
        raise ValueError("Every artifact needs versioned private retention.")
    versions = {}
    for artifact, record in zip(entry["artifacts"],retained):
        if not isinstance(record,dict) or set(record)!={"uri","version","sha256","readback_sha256","private","readback_by"}:
            raise ValueError("Incomplete private readback record.")
        uri=urlsplit(record["uri"]) if isinstance(record["uri"],str) else None
        if (uri is None or uri.scheme!="https" or not uri.hostname or uri.username is not None or uri.password is not None or uri.fragment
                or not isinstance(record["version"],str) or not record["version"].strip()
                or record["private"] is not True or record["readback_by"]!=reviewer):
            raise ValueError("Independent private versioned readback required.")
        digest=artifact.get("sha256")
        if not isinstance(digest,str) or not HASH.fullmatch(digest) or record["sha256"]!=digest or record["readback_sha256"]!=digest:
            raise ValueError("Local capture and retained readback hashes must match.")
        host=uri.hostname.lower()
        if ":" in host:
            host="["+host+"]"
        port=uri.port
        if port not in (None,443):
            host+=":"+str(port)
        canonical=("https",host,uri.path or "/",uri.query,record["version"])
        if versions.setdefault(canonical,digest)!=digest:
            raise ValueError("Conflicting hashes for the same immutable retained version.")
