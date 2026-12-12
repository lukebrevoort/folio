// Runs alongside tests/selection-feedback/check.rs in a temporary checkout.
#[test]
fn swift_receipts_drive_exact_selection_commands() {
    let mut runner = boot("ios");
    let rows = std::fs::read_to_string(std::env::var("FOLIO_RECEIPTS").unwrap()).unwrap();
    assert_eq!(rows.lines().count(), 13);
    let mut requests = 0;
    for line in rows.lines() {
        let cells: Vec<_> = line.split('\t').collect();
        let [
            field,
            expected,
            session,
            command,
            page,
            ok,
            outcome,
            changed,
            supported,
            silent,
        ] = cells[..]
        else {
            panic!("unexpected receipt shape")
        };
        begin(&mut runner, field);
        let receipt = vec![
            s(session),
            Number(command.parse().unwrap()),
            s(page),
            Bool(ok == "1"),
            s(outcome),
            s(changed),
            Bool(supported == "1"),
            Bool(silent == "1"),
        ];
        finish(
            &mut runner,
            receipt.clone(),
            "session",
            "A",
            true,
            expected == "1",
        );
        finish(&mut runner, receipt, "session", "A", true, false);
        requests += usize::from(expected == "1");
    }
    assert_eq!(requests, 2);
}
