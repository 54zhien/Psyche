//
//  StopSiblingSubagentTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ name: String, _ actual: Bool, _ expected: Bool) {
    if actual == expected {
        print("  ✅ \(name)")
    } else {
        print("  ❌ \(name) — expected \(expected), got \(actual)")
        failures += 1
    }
}
func checkSet(_ name: String, _ actual: Set<String>, _ expected: Set<String>) {
    if actual == expected {
        print("  ✅ \(name)")
    } else {
        print("  ❌ \(name) — expected \(expected.sorted()), got \(actual.sorted())")
        failures += 1
    }
}

// MARK: - Production rules, copied verbatim from the source

/// AgentJobRegistry.swift - `siblingSessions(ofChild:children:)`.
func siblingSessions(ofChild stopped: String,
                     children: [(child: String, parent: String)]) -> [String] {
    guard let parent = children.first(where: { $0.child == stopped })?.parent else {
        return [stopped]
    }
    return children.filter { $0.parent == parent }.map(\.child)
}

/// HelperRunner.swift - `delegationResultMayDriveParent(parentCancelled:delegationsMuted:)`.
func delegationResultMayDriveParent(parentCancelled: Bool, delegationsMuted: Bool) -> Bool {
    !parentCancelled && !delegationsMuted
}

/// The pre-fix behaviour of both rules, so the tests below show a real difference rather than asserting
/// that the new code equals itself.
func siblingSessions_beforeFix(ofChild stopped: String,
                               children: [(child: String, parent: String)]) -> [String] {
    [stopped]
}
func delegationResultMayDriveParent_beforeFix(parentCancelled: Bool,
                                              delegationsMuted: Bool) -> Bool {
    !parentCancelled
}

// MARK: - 1. Which sessions a card's Stop reaches

print("Stop reaches the whole sibling set")
do {
    let children = [
        (child: "childA", parent: "parent1"),
        (child: "childB", parent: "parent1"),
        (child: "childC", parent: "parent1"),
    ]
    checkSet("all three siblings are stopped",
             Set(siblingSessions(ofChild: "childB", children: children)),
             ["childA", "childB", "childC"])

    checkSet("before the fix only the tapped card stopped",
             Set(siblingSessions_beforeFix(ofChild: "childB", children: children)),
             ["childB"])
}

print("\nStop is scoped to the turn, not the app")
do {
    let children = [
        (child: "childA", parent: "parent1"),
        (child: "childB", parent: "parent1"),
        (child: "otherX", parent: "parent2"),
        (child: "otherY", parent: "parent2"),
    ]
    let hit = Set(siblingSessions(ofChild: "childA", children: children))
    checkSet("only this turn's agents are stopped", hit, ["childA", "childB"])
    check("another conversation's agents keep running",
          hit.contains("otherX") || hit.contains("otherY"), false)
}

print("\nDegenerate cases")
do {
    checkSet("an untracked child still stops itself",
             Set(siblingSessions(ofChild: "orphan", children: [])),
             ["orphan"])

    let single = [(child: "only", parent: "parent1")]
    checkSet("a lone agent is its own sibling set",
             Set(siblingSessions(ofChild: "only", children: single)),
             ["only"])
}

// MARK: - 2. Whether a finished sibling's result may drive the parent

print("\nA result that arrives after the Stop")
do {
    check("an ordinary result still drives the parent",
          delegationResultMayDriveParent(parentCancelled: false, delegationsMuted: false), true)

    check("a sibling's result is withheld after a card Stop",
          delegationResultMayDriveParent(parentCancelled: false, delegationsMuted: true), false)
    check("before the fix that same result drove the parent",
          delegationResultMayDriveParent_beforeFix(parentCancelled: false, delegationsMuted: true), true)

    check("stopping the conversation still withholds results",
          delegationResultMayDriveParent(parentCancelled: true, delegationsMuted: false), false)

    check("both flags set stay muted",
          delegationResultMayDriveParent(parentCancelled: true, delegationsMuted: true), false)
}

// MARK: - 3. The real case, replayed end to end

print("\nThe 2026-09-07 19:59:08 case, replayed")
do {
    let children = [
        (child: "70D41E65", parent: "4858431E"),
        (child: "boDFchild", parent: "4858431E"),
        (child: "thirdchild", parent: "4858431E"), // still running
    ]

    let stopped = Set(siblingSessions(ofChild: "70D41E65", children: children))
    check("the finished sibling's job is cancelled too", stopped.contains("boDFchild"), true)
    check("the still-running sibling is cancelled too", stopped.contains("thirdchild"), true)

    let parentCancelled = false
    let delegationsMuted = true
    check("the finished sibling's result does NOT reach the model",
          delegationResultMayDriveParent(parentCancelled: parentCancelled,
                                         delegationsMuted: delegationsMuted), false)

    check("muting is a decision about driving the parent, not about display",
          delegationResultMayDriveParent(parentCancelled: false, delegationsMuted: true)
              != delegationResultMayDriveParent(parentCancelled: false, delegationsMuted: false),
          true)
}

print(failures == 0 ? "\n✅ all checks passed" : "\n❌ \(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
