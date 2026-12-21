"""Independent Linux attestation checks; authenticity remains a human decision."""
import re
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
    for field in ("tools","fixtures"):
        value=review[field]
        if not isinstance(value,dict) or not value or any(not isinstance(k,str) or not k or not isinstance(v,str) or not v.strip() for k,v in value.items()):
            raise ValueError("Exact tool and fixture identities required.")
    if not {"Exact","Bun","Node","Swift","Chrome"}.issubset(review["tools"]):
        raise ValueError("Complete tool versions and identities required.")
    if review["tools"].get("Exact")!="26396c4acb2ac22328b0f72f84af28f460e73c75":
        raise ValueError("Exact pin mismatch.")
    notes=review["case_notes"]
    if not isinstance(notes,dict) or set(notes)!=set(entry["assertions"]) or any(not isinstance(v,str) or not v.strip() for v in notes.values()):
        raise ValueError("Expected/actual case notes required for every assertion.")
    retained=review["retention"]
    if not isinstance(retained,list) or len(retained)!=len(entry["artifacts"]):
        raise ValueError("Every artifact needs versioned private retention.")
    for artifact, record in zip(entry["artifacts"],retained):
        if not isinstance(record,dict) or set(record)!={"uri","version","sha256","readback_sha256","private","readback_by"}:
            raise ValueError("Incomplete private readback record.")
        if (not isinstance(record["uri"],str) or not record["uri"].startswith("https://")
                or not isinstance(record["version"],str) or not record["version"].strip()
                or record["private"] is not True or record["readback_by"]!=reviewer):
            raise ValueError("Independent private versioned readback required.")
        digest=artifact.get("sha256")
        if not isinstance(digest,str) or not HASH.fullmatch(digest) or record["sha256"]!=digest or record["readback_sha256"]!=digest:
            raise ValueError("Local capture and retained readback hashes must match.")
