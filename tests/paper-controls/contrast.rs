// Resolve the compiled colour pair as a host would. The picker uses flat fills.
// Composite children first so an ancestor's opacity dims its whole group once.
use super::{Kernel, NodeRef, PropId, node};
use exact_kernel::Color;

fn sample<'a>(k: &'a Kernel, mut n: NodeRef<'a>, dark: bool, text: bool) -> [f64; 3] {
    let mut rgb = [0.; 3];
    let mut alpha = 0.;
    let mut ink = text.then(|| n.text_color());
    loop {
        for color in ink.take().into_iter().chain(n.style.background_color) {
            let Color(value) = color.resolve(n.color_scheme_dark().unwrap_or(dark));
            let [r, g, b, a] = value.to_be_bytes();
            let cover = (1. - alpha) * f64::from(a) / 255.;
            for (v, channel) in rgb.iter_mut().zip([r, g, b]) {
                *v += cover * f64::from(channel) / 255.;
            }
            alpha += cover;
        }
        let opacity = f64::from(n.style.opacity);
        rgb = rgb.map(|v| v * opacity);
        alpha *= opacity;
        let Some(parent) = n.parent else { break };
        n = k.node(parent).unwrap();
    }
    assert!((alpha - 1.).abs() < 1e-6, "missing opaque backdrop");
    rgb
}

fn luminance(rgb: [f64; 3]) -> f64 {
    let [r, g, b] = rgb.map(|c| {
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    });
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

// Keep all captions at 4.5:1 even while waiting for an acknowledgement.
// The 3:1 checks protect the thumbnail pattern and both selection cues.
// These are picker design targets, including for inactive controls.
pub fn check<'a>(k: &'a Kernel) {
    let trigger = node(k, "paper-menu-button");
    let blocked = trigger.props.bool(PropId::Disabled).unwrap_or(false);
    let dimming = |button: NodeRef<'a>| {
        assert_eq!(button.style.opacity < 1., blocked);
        if blocked {
            // Own the disabled appearance to avoid a second dim by the host.
            assert_eq!(button.props.bool(PropId::DisabledStyled), Some(true));
        }
    };
    dimming(trigger);
    // Model the popover as open. Layout and colour survive visibility="hidden".
    let open = [node(k, "paper-menu").id];
    for dark in [false, true] {
        let visible = |n: NodeRef<'a>, text| {
            assert!(
                !k.css_hidden(n.id, &open),
                "hidden picker content {:?} at {:?}",
                n.props.str(PropId::TestId),
                n.frame
            );
            sample(k, n, dark, text)
        };
        let fill = |n| visible(n, false);
        let check = |name: &str, fg, bg, min: f64| {
            let (a, b) = (luminance(fg), luminance(bg));
            let ratio = (a.max(b) + 0.05) / (a.min(b) + 0.05);
            assert!(
                ratio >= min,
                "{name} dark={dark} blocked={blocked}: {ratio:.3} < {min}"
            );
        };
        let text = |id: &str| {
            let n = node(k, id);
            check(id, visible(n, true), fill(n), 4.5);
        };
        let thumbnail = |button: NodeRef<'a>, count| {
            let sheet = button.child_nodes().next().unwrap();
            assert_eq!(sheet.child_nodes().len(), count);
            for mark in sheet.child_nodes() {
                check("thumbnail guide", fill(mark), fill(sheet), 3.);
            }
        };

        text("paper-menu-current");
        let panel = fill(node(k, "paper-picker"));
        for (id, count) in [("blank", 0), ("ruled", 4), ("grid", 7), ("dot-grid", 12)] {
            let choice = node(k, &format!("paper-{id}"));
            text(&format!("label-{id}"));
            thumbnail(choice, count);
            let underline = choice.child_nodes().next_back().unwrap();
            if choice.props.str(PropId::AccessibilityPressed) == Some("true") {
                thumbnail(trigger, count);
                check("selection vs panel", fill(choice), panel, 3.);
                check("selection underline", fill(underline), fill(choice), 3.);
            } else {
                assert_eq!(fill(choice), panel, "unexpected selected fill on {id}");
                assert_eq!(fill(underline), panel, "unexpected underline on {id}");
            }
            dimming(choice);
        }
    }
}
