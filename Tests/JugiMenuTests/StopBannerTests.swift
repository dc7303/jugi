import Foundation
import JugiCore
import JugiMenuCore
import Testing

private let id = try! JobID("daily-report")

struct StopBannerCase: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let error: any Error & Sendable
    let expected: String
}

/// The panel says what went wrong in its own words, which point to Stop run and not to a command. A banner about a stop
/// goes away when a stop of the same job succeeds.
@Test(arguments: [
    StopBannerCase(
        testDescription: "the run is still going", error: StopError.stillRunning(id, waited: .seconds(15)),
        expected: "Daily report is still running 15 seconds after Stop run. Choose Stop run again to wait longer."
    ),
    StopBannerCase(
        testDescription: "another process holds the lock", error: StopError.notItsRun(id, holder: 4242),
        expected: "jugi did not stop Daily report, because process 4242, which holds the job's lock, is not the run that jugi started."
    ),
    StopBannerCase(
        testDescription: "the signal was refused", error: StopError.cannotSignal(id, pid: 4242, problem: "Operation not permitted"),
        expected: "jugi could not stop the run of Daily report: Operation not permitted."
    ),
    StopBannerCase(
        testDescription: "the job is gone", error: JugiError.jobNotFound(id),
        expected: "There is no job named daily-report. Run jugi list to see the jobs."
    ),
])
func whenStopRunFailsTheBannerSaysWhatWentWrong(_ test: StopBannerCase) {
    let banner = Banner.stopFailed(test.error, name: "Daily report", id: id)
    #expect(banner == Banner(test.expected, about: .stop(id)))
    #expect(banner.after(.stop(id)) == nil)
    #expect(banner.after(.run(id)) == banner)
}

@Test func whenDeleteFindsTheJobRunningTheBannerPointsToStopRun() {
    #expect(
        Banner.deleteFailed(JugiError.jobRunning(id), name: "Daily report", id: id)
            == Banner("Daily report is running, so jugi did not delete it. Choose Stop run in its menu, then delete it.", about: .delete(id))
    )
    let gone = JugiError.jobNotFound(id)
    #expect(Banner.deleteFailed(gone, name: "Daily report", id: id) == Banner("\(gone)", about: .delete(id)))
}
