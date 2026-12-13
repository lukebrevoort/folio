# Synthetic startup receipt

This Linux check exercises the evidence needed to time a saved page becoming visible.
It has no native producer. All source labels, observations and intervals in the sample
are fixture data. Use Python 3.10+ from the repository root.

```sh
cd verification/performance
python3 -B startup.py startup_plan.json startup_synthetic.json
python3 -B -m unittest discover -s . -p 'test_*.py' -v
```

The command reads the plan independently of the receipt. Keep the planned trial,
build, process identities, notebook, target, revision, saved archive, neighbor file,
root, visit and canvas fixed. The fixture digests are SHA-256 over the UTF-8 bytes
of `sample:guide/left/right` and `sample:neighbor:other page` without newlines.
The validator checks consistency. It cannot attest the plan, process exit,
pixel sampling, edit delivery or disk reads.

## Evidence and outcomes

The receipt pairs the existing [schema 1 reopen proof](README.md#paired-reopen-evidence)
with an ordered list of observations. A separate reader process and its own time origin
are required. Use strictly increasing unsigned integer nanoseconds within each process.
The synthetic clock stands in for a process-local monotonic clock.

- Read the neighbor file before saving. The writer must finish its target saves and
  independently read the latest acknowledged revision. Earlier acknowledgement digests
  may be omitted. Every supplied digest must be 64 lowercase hexadecimal characters
  and cannot be a single repeated character. Confirm that process exited.
- In the reader, mark process entry, root attachment, notebook readiness, page readiness,
  drawing assignment and the first verified visible render, in that order. Entry and page
  readiness coincide with the paired begin and target. Input readiness must follow
  assignment and precede the first verified render in this serial workload.
- Check the neighbor again. Erase only the new left mark, observe the edited frame,
  undo and observe restoration. Read the neighbor a final time. These later checks
  must pass before reporting any time. Their durations are excluded.
- Each synthetic mask represents the prior mark, left mark, right mark and a clear
  paper region, in that order. The required sequence is `1110`, `1010`, `1110` on the
  same input-enabled canvas with advancing frame IDs. `opened_revision` always names
  the saved baseline. It makes no claim about later save tickets.

Exit **0** means the synthetic proof passed. Only reader intervals are emitted.
The example totals 90,000,000 ns. Exit **2** rejects invalid evidence. Exit **3**
marks an explicitly unavailable visible observation as inconclusive. Neither failure
nor uncertainty supplies a duration. For exit 3, replace the first render and the
entire remaining suffix with this final observation after the valid prefix.

```json
{"event":"unavailable","missing":"first_visible_render","reason":"no-same-clock-pixels",
 "clock":"synthetic","session":"trial17-reader","at_ns":95000000}
```

## Later measurement proposal

On a separately approved integrated build, buffer small timestamped records on one
in-process monotonic clock. Sample at the earliest app entry, the actual root attaching
to its window, resolved notebook, verified page archive, drawing installation and input
readiness. Bind each observation to that run and to the identities available at the
time. Preserve raw ordering and export after the trial. If work overlaps or the
observed order differs from this workload, retain the trace for review without
sorting it into a pass.

Require independent evidence of actual presented content to name the visible endpoint.
A view callback, model stroke count, scheduled frame or elapsed delay alone cannot
establish that. If pixels are available only in a video, keep its frame times in a
separate series and report the in-process visible endpoint as inconclusive. Never
subtract process, host or recording timestamps from one another. Hold build, fixture,
runtime, device state and recording conditions fixed before comparing repeat trials.
