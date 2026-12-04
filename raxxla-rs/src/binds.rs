use anyhow::{Context, Result};
use std::collections::{BTreeSet, HashMap};
use xmltree::{Element, XMLNode};

pub fn is_gamepad_device(device: &str) -> bool {
    device == "GamePad" || device.starts_with("28DE")
}

pub fn has_gamepad(el: &Element) -> bool {
    for (k, v) in &el.attributes {
        if k.eq_ignore_ascii_case("Device") && is_gamepad_device(v) {
            return true;
        }
    }
    for child in &el.children {
        if let XMLNode::Element(c) = child {
            if has_gamepad(c) {
                return true;
            }
        }
    }
    false
}

pub fn normalized_xml(el: &Element) -> Result<String> {
    let mut buf = Vec::new();
    el.write_with_config(&mut buf, xmltree::EmitterConfig::new().perform_indent(false))
        .context("failed to write xml")?;
    Ok(String::from_utf8(buf).context("xml not utf-8")?)
}

pub fn node_signature(el: Option<&Element>) -> Result<String> {
    match el {
        None => Ok("<absent>".to_string()),
        Some(e) => normalized_xml(e),
    }
}

fn element_children<'a>(el: &'a Element) -> Vec<&'a Element> {
    el.children.iter().filter_map(|n| match n {
        XMLNode::Element(e) => Some(e),
        _ => None,
    }).collect()
}

fn element_children_mut_indices(el: &Element) -> Vec<usize> {
    el.children.iter().enumerate().filter_map(|(i, n)| match n {
        XMLNode::Element(_) => Some(i),
        _ => None,
    }).collect()
}

fn get_child_element<'a>(el: &'a Element, name: &str) -> Option<&'a Element> {
    el.children.iter().find_map(|n| match n {
        XMLNode::Element(e) if e.name == name => Some(e),
        _ => None,
    })
}

fn get_child_element_mut<'a>(el: &'a mut Element, name: &str) -> Option<&'a mut Element> {
    el.get_mut_child(name)
}

#[derive(Debug, Clone, Default)]
pub struct MergeResult {
    pub merged_xml: String,
    pub protected_blocks: Vec<String>,
}

pub fn merge_common(
    source_xml: &str,
    other_xml: &str,
    previous_source_xml: &str,
    variant_specific_blocks: &[String],
    state_protected_blocks: &[String],
) -> Result<MergeResult> {
    let source = Element::parse(source_xml.as_bytes()).context("parse source")?;
    let other = Element::parse(other_xml.as_bytes()).context("parse other")?;
    let previous = Element::parse(previous_source_xml.as_bytes()).context("parse previous")?;

    let mut protected: BTreeSet<String> = BTreeSet::new();
    for n in variant_specific_blocks.iter().chain(state_protected_blocks.iter()) {
        if !n.trim().is_empty() { protected.insert(n.clone()); }
    }
    for doc in [&source, &other, &previous] {
        for c in element_children(doc) {
            if has_gamepad(c) { protected.insert(c.name.clone()); }
        }
    }
    let protected_blocks: Vec<String> = protected.iter().cloned().collect();

    let mut merged = source.clone();

    // First pass: replace/modify protected blocks in merged (from source) with other, syncing common non-gamepad slots
    let other_by_tag: HashMap<String, Vec<Element>> = group_by_tag(&other);
    let prev_by_tag: HashMap<String, Vec<Element>> = group_by_tag(&previous);

    // Build by iterating merged.children and tracking element indices
    let mut elem_index_by_tag: HashMap<String, usize> = HashMap::new();
    let mut merged_children_out: Vec<XMLNode> = Vec::new();
    for node in merged.children.into_iter() {
        match node {
            XMLNode::Element(mut e) => {
                let tag = e.name.clone();
                let idx = elem_index_by_tag.entry(tag.clone()).or_insert(0);
                let index = *idx;
                *idx += 1;
                if protected.contains(&tag) {
                    let matching = other_by_tag.get(&tag);
                    let prevs = prev_by_tag.get(&tag);
                    if let Some(matching) = matching {
                        if index < matching.len() {
                            let mut replacement = matching[index].clone();
                            // sync common non-gamepad slots from source element e into replacement
                            for slot in ["Primary", "Secondary"] {
                                let incoming = get_child_element(&e, slot).cloned();
                                let outgoing = get_child_element(&replacement, slot).cloned();
                                let old_slot = prevs.and_then(|v| v.get(index)).and_then(|p| get_child_element(p, slot)).cloned();
                                if incoming.is_none() || outgoing.is_none() { continue; }
                                let incoming = incoming.unwrap();
                                let outgoing_el = outgoing.unwrap();
                                let old_ref = old_slot.as_ref();
                                let old_has_gp = old_ref.map(has_gamepad).unwrap_or(false);
                                if has_gamepad(&incoming) || has_gamepad(&outgoing_el) || old_has_gp { continue; }
                                let inc_sig = node_signature(Some(&incoming))?;
                                let old_sig = node_signature(old_ref)?;
                                let out_sig = node_signature(Some(&outgoing_el))?;
                                if inc_sig == old_sig { continue; }
                                if incoming.attributes.get("Device").map(|s| s.as_str()) == Some("{NoDevice}") && out_sig != old_sig { continue; }
                                // replace outgoing slot in replacement with incoming
                                if let Some(slot_mut) = get_child_element_mut(&mut replacement, slot) {
                                    *slot_mut = incoming;
                                }
                            }
                            merged_children_out.push(XMLNode::Element(replacement));
                        } else {
                            // remove: skip
                        }
                    } else {
                        // no matching in other, remove
                    }
                } else {
                    merged_children_out.push(XMLNode::Element(e));
                }
            }
            other_node => merged_children_out.push(other_node),
        }
    }

    // Second pass: append protected blocks from other that are beyond counts in source
    let mut seen: HashMap<String, usize> = HashMap::new();
    let mut source_counts: HashMap<String, usize> = HashMap::new();
    for c in element_children(&source) {
        *source_counts.entry(c.name.clone()).or_insert(0) += 1;
    }
    for node in &other.children {
        if let XMLNode::Element(e) = node {
            let tag = e.name.clone();
            let idx = seen.entry(tag.clone()).or_insert(0);
            let index = *idx;
            *idx += 1;
            let src_count = source_counts.get(&tag).copied().unwrap_or(0);
            if protected.contains(&tag) && index >= src_count {
                merged_children_out.push(XMLNode::Element(e.clone()));
            }
        }
    }

    let mut out_doc = source.clone();
    out_doc.children = merged_children_out;
    let merged_xml = normalized_xml(&out_doc)?;
    Ok(MergeResult { merged_xml, protected_blocks })
}

fn group_by_tag(el: &Element) -> HashMap<String, Vec<Element>> {
    let mut m: HashMap<String, Vec<Element>> = HashMap::new();
    for c in element_children(el) {
        m.entry(c.name.clone()).or_default().push(c.clone());
    }
    m
}

pub fn assert_variant(xml: &str, kind: &str) -> Result<()> {
    let doc = Element::parse(xml.as_bytes()).context("parse xml")?;
    if kind == "Sticks" && has_gamepad(&doc) {
        anyhow::bail!("Sticks variant contains a GamePad or 28DE* device, including a modifier; refusing to install.");
    }
    if doc.attributes.get("PresetName").map(|s| s.as_str()) != Some("Custom") {
        anyhow::bail!("PresetName must remain Custom.");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn root(children: &str) -> String {
        format!(r#"<Root PresetName="Custom">{}</Root>"#, children)
    }

    #[test]
    fn gamepad_detection() {
        let xml = root(r#"<YawAxis><Binding Device="GamePad" Key="Pad_RStickX"/></YawAxis>"#);
        let doc = Element::parse(xml.as_bytes()).unwrap();
        assert!(has_gamepad(&doc));
        assert!(is_gamepad_device("GamePad"));
        assert!(is_gamepad_device("28DE11FF"));
        assert!(!is_gamepad_device("Keyboard"));
    }

    #[test]
    fn assert_variant_rejects_sticks_with_gamepad() {
        let xml = root(r#"<YawAxis><Binding Device="GamePad" Key="Pad_RStickX"/></YawAxis>"#);
        assert!(assert_variant(&xml, "Sticks").is_err());
        assert!(assert_variant(&xml, "Pad").is_ok());
    }

    #[test]
    fn merge_keeps_protected_gamepad_block_from_other() {
        let source = root(r#"<YawAxis><Primary Device="Keyboard" Key="A"/></YawAxis><ThrottleAxis><Primary Device="GamePad" Key="Pad_RY"/></ThrottleAxis>"#);
        let other  = root(r#"<YawAxis><Primary Device="Keyboard" Key="B"/></YawAxis><ThrottleAxis><Primary Device="GamePad" Key="Pad_LY"/></ThrottleAxis>"#);
        let prev   = root(r#"<YawAxis><Primary Device="Keyboard" Key="A"/></YawAxis><ThrottleAxis><Primary Device="GamePad" Key="Pad_RY"/></ThrottleAxis>"#);
        let res = merge_common(&source, &other, &prev, &[], &[]).unwrap();
        // YawAxis not protected (no gamepad) -> should keep source value A
        assert!(res.merged_xml.contains(r#"Key="A""#));
        // ThrottleAxis has gamepad -> protected, should come from other (Pad_LY)
        assert!(res.merged_xml.contains(r#"Pad_LY"#));
    }

    #[test]
    fn merge_fixture_golden_properties() {
        let source = include_str!("../tests/fixtures/source.xml");
        let other = include_str!("../tests/fixtures/other.xml");
        let prev = include_str!("../tests/fixtures/previous.xml");
        let res = merge_common(source, other, prev, &[], &[]).unwrap();
        assert!(res.merged_xml.contains("Key_D"));
        assert!(!res.merged_xml.contains("Key_A"));
        assert!(res.merged_xml.contains("Pad_LStickY"));
        assert!(res.merged_xml.contains("Pad_LBumper"));
    }

    #[test]
    fn real_world_binds_merge_smoke() {
        // Local-only fixtures (gitignored). Skip when not present.
        let base = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let live_p = base.join("live.binds");
        let pad_p = base.join("pad.binds");
        let sticks_p = base.join("sticks.binds");
        if !live_p.exists() || !pad_p.exists() || !sticks_p.exists() {
            eprintln!("skipping real_world_binds_merge_smoke: local fixtures missing");
            return;
        }
        let live = std::fs::read_to_string(live_p).unwrap();
        let pad = std::fs::read_to_string(pad_p).unwrap();
        let sticks = std::fs::read_to_string(sticks_p).unwrap();
        let variant_specific: Vec<String> = vec![
            "AutoBreakBuggyButton","BuggyCycleFireGroupNext","BuggyCycleFireGroupPrevious","BuggyPitchAxis","BuggyPrimaryFireButton","BuggyRollAxisRaw","BuggySecondaryFireButton","BuggyThrottleRange","BuggyTurretPitchAxisRaw","BuggyTurretYawAxisRaw","CycleNextPanel","CyclePreviousPanel","DecreaseSpeedButtonPartial","DriveAssistDefault","DriveSpeedAxis","EjectAllCargo_Buggy","FocusCommsPanel_Buggy","FocusLeftPanel_Buggy","FocusRadarPanel_Buggy","FocusRightPanel_Buggy","GalaxyMapOpen_Buggy","HeadlightsBuggyButton","IncreaseEnginesPower_Buggy","IncreaseSpeedButtonPartial","IncreaseSystemsPower_Buggy","IncreaseWeaponsPower_Buggy","PlayerHUDModeToggle_Buggy","RecallDismissShip","ResetPowerDistribution_Buggy","SelectTarget_Buggy","SteeringAxis","SystemMapOpen_Buggy","ToggleBuggyTurretButton","ToggleCargoScoop_Buggy","ToggleDriveAssist","UI_Back","UI_Down","UI_Left","UI_Right","UI_Select","UI_Toggle","UI_Up","VerticalThrustersButton","FocusCommsPanel_Humanoid","HumanoidBattery","HumanoidEmoteWheelButton","HumanoidSelectUtilityWeaponButton","HumanoidToggleFlashlightButton","HumanoidToggleNightVisionButton"
        ].into_iter().map(String::from).collect();
        let state_protected: Vec<String> = vec!["HumanoidCrouchButton","HumanoidForwardAxis","HumanoidItemWheelButton_XAxis","HumanoidItemWheelButton_YAxis","HumanoidJumpButton","HumanoidMeleeButton","HumanoidOpenAccessPanelButton","HumanoidPitchAxis","HumanoidPrimaryFireButton","HumanoidPrimaryInteractButton","HumanoidReloadButton","HumanoidRotateAxis","HumanoidSprintButton","HumanoidStrafeAxis","HumanoidSwitchWeapon","HumanoidThrowGrenadeButton","HumanoidToggleToolModeButton","HumanoidUtilityWheelCycleMode","HumanoidZoomButton"].into_iter().map(String::from).collect();
        assert_variant(&sticks, "Sticks").unwrap();
        assert_variant(&pad, "Pad").unwrap();
        let res = merge_common(&live, &sticks, &live, &variant_specific, &state_protected).unwrap();
        assert!(res.merged_xml.contains("<Root"));
        assert!(res.merged_xml.contains("PresetName=\"Custom\""));
        assert!(!res.protected_blocks.is_empty());
    }
}
