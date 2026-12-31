import Foundation

@main
struct PortableRuntimeGuardTests {
    static func main() throws {
        typealias Scenario = AxisPortableRuntimeGuard.SyntheticScenario
        typealias State = AxisPortableRuntimeGuardState
        // Production has no configured publisher trust, and reaches no home
        // or filesystem classifier. This remains an explicit hard gate.
        precondition(AxisPortableRuntimeGuard.inspectProduction() == .unavailable)
        let cases: [(Scenario,State)] = [
            (.absent,.newInstallationConsentRequired),
            (.emptyParent,.unknownExisting),
            (.oldWithoutMarker,.unknownExisting),
            (.preparedEmpty,.preparedNeedsRecovery),
            (.preparedPartial,.preparedNeedsRecovery),
            (.boundComplete,.boundMetadataOnly),
            (.missingToken,.unknownExisting),
            (.missingDB,.unknownExisting),
            (.missingLock,.unknownExisting),
            (.wrongUID,.unknownExisting),
            (.wrongApp,.unknownExisting),
            (.wrongRuntimeBinding,.unknownExisting),
            (.markerReplay,.unknownExisting),
            (.malformedMarker,.unknownExisting),
            (.duplicateMarkerKey,.unknownExisting),
            (.nonCanonicalMarker,.unknownExisting),
            (.preparedWithBoundIdentity,.unknownExisting),
            (.unknownFile,.unknownExisting),
            (.unsafeTokenMode,.unsafeExisting),
            (.tokenHardlink,.unsafeExisting),
            (.markerSymlink,.unsafeExisting),
            (.markerHardlink,.unsafeExisting),
            (.runtimeSymlink,.unsafeExisting),
            (.unsafeParentMode,.unsafeExisting),
            (.supportSymlink,.unsafeExisting),
            (.wrongSuffix,.unsafeExisting),
            (.remoteComplete,.boundMetadataOnly),
            (.remoteIncomplete,.unknownExisting)
        ]
        precondition(cases.count == Scenario.allCases.count)
        for (scenario,expected) in cases {
            let actual = try AxisPortableRuntimeGuard.syntheticClassify(scenario)
            precondition(actual == expected, "\(scenario) expected \(expected), got \(actual)")
        }
        // Each fixture factory verifies deletion of its own temporary tree.
        print("portable runtime guard: \(cases.count) private synthetic scenarios PASS, production unavailable, each fixture cleaned")
    }
}
