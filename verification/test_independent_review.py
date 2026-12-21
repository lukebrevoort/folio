import copy
import unittest
from independent_review import validate_review

class ReviewTests(unittest.TestCase):
    def sample(self):
        binding={key:char*40 for key,char in zip(("candidate_sha","candidate_tree","main_sha","merge_sha","merge_tree"),"abcde")}
        digest="f"*64
        review=dict(binding=binding,builder="builder",reviewer="reviewer",designation="Luke decision record",
            mode="actively-observed",workspace="approved Linux",
            tools={"Exact":"26396c4acb2ac22328b0f72f84af28f460e73c75",**{k:dict(version=v,sha256=digest) for k,v in {"Bun":"1.4.2","Node":"24.22.3","Swift":"6.2.3","Chrome":"151"}.items()}},
            fixtures={k:digest for k in ("harness","seed","adapter")},case_notes={"case":{"expected":"matching","actual":"matching"}},
            retention=[dict(uri="https://private.invalid/evidence",version="v1",sha256=digest,readback_sha256=digest,private=True,readback_by="reviewer")])
        return dict(review=review,assertions={"case":"passed"},artifacts=[{"sha256":digest}]),binding
    def test_complete_human_attestation(self):
        entry,binding=self.sample()
        validate_review(entry,binding,"builder","reviewer","Luke decision record")
    def test_stale_all_bindings(self):
        for key in self.sample()[1]:
            entry,binding=self.sample();entry["review"]["binding"]=dict(binding);entry["review"]["binding"][key]="0"*40
            with self.assertRaises(ValueError):
                validate_review(entry,binding,"builder","reviewer","Luke decision record")
    def test_independence_missing_notes_and_bad_readback(self):
        for mutation in (
            lambda r:r.update(reviewer="builder"),
            lambda r:r.update(case_notes={}),
            lambda r:r["retention"][0].update(readback_sha256="0"*64),
            lambda r:r["retention"][0].update(private=False),
            lambda r:r.update(designation="other"),
            lambda r:r.update(mode="watched-video"),
            lambda r:r["tools"]["Bun"].update(version="wrong"),
            lambda r:r["fixtures"].update(seed="pinned digest"),
            lambda r:r["retention"][0].update(uri="https://"),
            lambda r:r["retention"][0].update(uri="https://user:pass@private.invalid")):
            entry,binding=self.sample();mutation(entry["review"])
            with self.assertRaises(ValueError):
                validate_review(entry,binding,"builder","reviewer","Luke decision record")


    def test_retained_version_conflict_canonical_aliases(self):
        for location in ("https://private.invalid/evidence",
                         "https://PRIVATE.INVALID:443/evidence"):
            entry,binding=self.sample()
            entry["artifacts"].append({"sha256":"a"*64})
            retained=copy.deepcopy(entry["review"]["retention"][0])
            retained.update(uri=location,sha256="a"*64,readback_sha256="a"*64)
            entry["review"]["retention"].append(retained)
            with self.assertRaisesRegex(ValueError,"Conflicting hashes"):
                validate_review(entry,binding,"builder","reviewer","Luke decision record")

    def test_retention_fragment_rejected(self):
        entry,binding=self.sample()
        entry["review"]["retention"][0]["uri"]+="#alias"
        with self.assertRaises(ValueError):
            validate_review(entry,binding,"builder","reviewer","Luke decision record")

if __name__=="__main__":
    unittest.main()
