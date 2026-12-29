import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

final class LeaseLedgerTests: GateTestCase {
    // MARK: 首次 hold / 写前日志

    func testFirstHoldWritesStateBeforePmsetAndMarksDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        var stateAtWrite: (Bool, Bool)?
        env.writer.onSet = { on in
            guard on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtWrite = (s.gateOwned, s.desired)
        }

        let result = env.ledger.hold(for: 1)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.errorCode, .none)
        XCTAssertTrue(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 1)
        XCTAssertTrue(result.gateOn)
        XCTAssertTrue(result.gateOwned)
        XCTAssertTrue(result.desired)
        XCTAssertFalse(result.gateCleared)
        XCTAssertEqual(env.writer.setCalls, [true])
        // 写前日志不变量：pmset 1 之前 state 必为 {gate_owned:true, desired:true}
        XCTAssertEqual(stateAtWrite?.0, true, "gate_owned must be true before pmset 1")
        XCTAssertEqual(stateAtWrite?.1, true, "desired must be true before pmset 1")
        assertState(env, owned: true, desired: true)
        XCTAssertTrue(logText(env).contains("pmset-write target=1 ok=true"))
        XCTAssertTrue(logText(env).contains("hold pid=100 count=1 gate=1 desired=true result=ok"))
    }

    func testSameConnectionHoldIsIdempotent() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        XCTAssertTrue(env.ledger.hold(for: 1).ok)
        let second = env.ledger.hold(for: 1)
        XCTAssertTrue(second.ok)
        XCTAssertTrue(second.leaseHeld)
        XCTAssertEqual(second.leaseCount, 1)
        XCTAssertEqual(second.desired, true)
        XCTAssertEqual(env.writer.setCalls, [true], "idempotent hold must not write pmset again")
        XCTAssertTrue(logText(env).contains("hold pid=100 count=1 already=true desired=true"))
        assertState(env, owned: true, desired: true)
    }

    func testSecondConnectionHoldIncrementsCountWithoutPmsetWrite() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        XCTAssertTrue(env.ledger.hold(for: 1).ok)
        let second = env.ledger.hold(for: 2)
        XCTAssertTrue(second.ok)
        XCTAssertTrue(second.leaseHeld)
        XCTAssertEqual(second.leaseCount, 2)
        XCTAssertEqual(second.desired, true)
        XCTAssertTrue(second.gateOn)
        XCTAssertEqual(env.writer.setCalls, [true], "second holder must not write pmset")
        assertState(env, owned: true, desired: true)
        XCTAssertTrue(logText(env).contains("hold pid=200 count=2 already=true desired=true"))

        let state1 = env.ledger.state(for: 1)
        let state2 = env.ledger.state(for: 2)
        XCTAssertTrue(state1.leaseHeld)
        XCTAssertTrue(state2.leaseHeld)
        XCTAssertEqual(state1.leaseCount, 2)
        XCTAssertEqual(state2.leaseCount, 2)
    }

    // MARK: release

    func testReleaseNonLastKeepsGateAndDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        _ = env.ledger.hold(for: 2)

        let first = env.ledger.release(for: 1)
        XCTAssertTrue(first.ok)
        XCTAssertFalse(first.leaseHeld)
        XCTAssertEqual(first.leaseCount, 1)
        XCTAssertFalse(first.gateCleared)
        XCTAssertTrue(first.gateOwned)
        XCTAssertTrue(first.desired)
        XCTAssertEqual(env.writer.setCalls, [true], "non-last release must not write pmset 0")
        assertState(env, owned: true, desired: true)
        XCTAssertTrue(logText(env).contains("release pid=100 count=1 gate=1 desired=true result=ok"))
        XCTAssertFalse(env.ledger.isHeld(1))
        XCTAssertTrue(env.ledger.isHeld(2))

        var stateAtOff: (Bool, Bool)?
        env.writer.onSet = { on in
            guard !on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtOff = (s.gateOwned, s.desired)
        }
        let last = env.ledger.release(for: 2)
        XCTAssertTrue(last.ok)
        XCTAssertFalse(last.leaseHeld)
        XCTAssertEqual(last.leaseCount, 0)
        XCTAssertTrue(last.gateCleared)
        XCTAssertFalse(last.gateOn)
        XCTAssertFalse(last.gateOwned)
        XCTAssertFalse(last.desired)
        XCTAssertEqual(env.writer.setCalls, [true, false])
        // 写前日志不变量：pmset 0 之前 state 为 {owned:true, desired:false}
        XCTAssertEqual(stateAtOff?.0, true, "gate_owned must be true before pmset 0")
        XCTAssertEqual(stateAtOff?.1, false, "desired=false must be persisted before pmset 0")
        assertState(env, owned: false, desired: false)
        XCTAssertTrue(logText(env).contains("release pid=200 count=0 gate=0 desired=false result=ok"))
    }

    func testReleaseSweepByNonHolderWhenCountZero() {
        // desired=true 且 count=0：显式 release 仍需确保关闭并清 desired
        let env = makeEnvironment(prepareState: { $0.saveState(gateOwned: false, desired: true) })
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        var stateAtOff: (Bool, Bool)?
        env.writer.onSet = { on in
            guard !on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtOff = (s.gateOwned, s.desired)
        }
        let result = env.ledger.release(for: 1)
        XCTAssertTrue(result.ok)
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertTrue(result.gateCleared)
        XCTAssertFalse(result.gateOn)
        XCTAssertFalse(result.gateOwned)
        XCTAssertFalse(result.desired)
        XCTAssertEqual(env.writer.setCalls, [false], "sweep writes pmset 0 even if gate was already off")
        XCTAssertEqual(stateAtOff?.0, true)
        XCTAssertEqual(stateAtOff?.1, false)
        assertState(env, owned: false, desired: false)
        XCTAssertTrue(logText(env).contains("release-sweep count=0 gate=0 desired=false"))
    }

    func testReleaseByNonHolderWithOtherHoldersDoesNotWriteOrChangeDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        let result = env.ledger.release(for: 2)
        XCTAssertTrue(result.ok)
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 1)
        XCTAssertFalse(result.gateCleared)
        XCTAssertTrue(result.desired)
        XCTAssertEqual(env.writer.setCalls, [true], "non-holder release with count>0 must not write pmset")
        assertState(env, owned: true, desired: true)
        let again = env.ledger.release(for: 2)
        XCTAssertTrue(again.ok)
        XCTAssertEqual(again.leaseCount, 1)
        XCTAssertEqual(env.writer.setCalls, [true])
        XCTAssertTrue(env.ledger.isHeld(1))
    }

    // MARK: hold 失败回滚

    func testHoldFailureRollsBackStateAndDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.writer.failNextOnCount = 1
        var stateAtWrite: (Bool, Bool)?
        env.writer.onSet = { on in
            guard on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtWrite = (s.gateOwned, s.desired)
        }
        let result = env.ledger.hold(for: 1)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, .gateWriteFailed)
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertFalse(result.gateOn)
        XCTAssertFalse(result.gateOwned)
        XCTAssertFalse(result.desired)
        XCTAssertFalse(result.gateCleared)
        XCTAssertEqual(stateAtWrite?.0, true, "pre-write state still written before failed pmset")
        XCTAssertEqual(stateAtWrite?.1, true)
        XCTAssertEqual(env.writer.setCalls, [true])
        // 回滚到调用前：{owned:false, desired:false}
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.ledger.leaseCount, 0)
        XCTAssertFalse(env.ledger.gateOwned)
        XCTAssertFalse(env.ledger.desired)
        XCTAssertTrue(logText(env).contains("pmset-write target=1 ok=false"))
        XCTAssertTrue(logText(env).contains("hold pid=100 count=0 gate=0 desired=false result=failed"))

        // 重试成功
        let retry = env.ledger.hold(for: 1)
        XCTAssertTrue(retry.ok)
        XCTAssertTrue(retry.leaseHeld)
        XCTAssertEqual(retry.leaseCount, 1)
        XCTAssertEqual(env.writer.setCalls, [true, true])
        assertState(env, owned: true, desired: true)
    }

    func testHoldFailureRollsBackDesiredToPreviousTrue() {
        // 调用前 desired=true（例如上次断连保留授权、无租约）：hold 失败必须回滚 desired 到 true，而不是留在 true 或误清
        let env = makeEnvironment(prepareState: { $0.saveState(gateOwned: false, desired: true) })
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.writer.failNextOnCount = 1
        let result = env.ledger.hold(for: 1)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, .gateWriteFailed)
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertFalse(result.gateOn)
        XCTAssertFalse(result.gateOwned)
        XCTAssertTrue(result.desired, "desired must roll back to previous true")
        assertState(env, owned: false, desired: true)
        XCTAssertTrue(logText(env).contains("hold pid=100 count=0 gate=0 desired=true result=failed"))
    }

    func testHoldStateWriteFailureDoesNotTouchPmset() {
        // 用一个普通文件占住 state 目录路径，令原子写必然失败（不依赖权限/root 身份）
        let root = makeTempDirectory("statefail")
        let blocker = root.appendingPathComponent("blocker")
        try! "not a directory".write(to: blocker, atomically: true, encoding: .utf8)
        let statePath = blocker.appendingPathComponent("state.plist").path
        let pinPath = root.appendingPathComponent("pin.plist").path
        let logPath = root.appendingPathComponent("gate.log").path
        let store = GateStore(configuration: GateStoreConfiguration(pinPath: pinPath, statePath: statePath, supportDirectory: blocker.path, enforceOwnership: false))
        let log = GateLog(path: logPath)
        let writer = FakeGateWriter()
        let ledger = LeaseLedger(writer: writer, store: store, log: log)
        _ = ledger.reconcile()
        ledger.registerConnection(id: 1, pid: 100)
        let result = ledger.hold(for: 1)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, .internalError)
        XCTAssertEqual(result.message, "state-write-failed")
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertTrue(writer.setCalls.isEmpty, "state write failure must abort before pmset")
        XCTAssertEqual(ledger.leaseCount, 0)
        let text = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("state-write-failed op=hold desired=false"), text)
    }

    // MARK: release / sweep 失败

    func testReleaseClearFailureKeepsOwnedDesiredFalseAndRetryWorks() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        env.writer.failAllOff = true
        var stateAtOff: (Bool, Bool)?
        env.writer.onSet = { on in
            guard !on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtOff = (s.gateOwned, s.desired)
        }
        let result = env.ledger.release(for: 1)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, .gateClearFailed)
        XCTAssertFalse(result.leaseHeld)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertTrue(result.gateOn)
        XCTAssertTrue(result.gateOwned)
        XCTAssertFalse(result.desired)
        XCTAssertFalse(result.gateCleared)
        XCTAssertEqual(stateAtOff?.0, true)
        XCTAssertEqual(stateAtOff?.1, false, "desired=false must already be on disk when pmset 0 fails")
        assertState(env, owned: true, desired: false)
        XCTAssertEqual(env.ledger.leaseCount, 0)
        XCTAssertTrue(env.ledger.gateOwned)
        XCTAssertFalse(env.ledger.desired)
        XCTAssertFalse(env.ledger.canIdleExit, "owned=true must block idle exit for retry/reconcile")
        XCTAssertTrue(logText(env).contains("pmset-write target=0 ok=false"))
        XCTAssertTrue(logText(env).contains("release pid=100 count=0 gate=1 desired=false result=failed"))

        // 再次 release（未持有、count=0）走 sweep 重试并清 owned
        env.writer.failAllOff = false
        let retry = env.ledger.release(for: 1)
        XCTAssertTrue(retry.ok)
        XCTAssertTrue(retry.gateCleared)
        XCTAssertFalse(retry.gateOwned)
        XCTAssertFalse(retry.desired)
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.writer.setCalls, [true, false, false])
        XCTAssertFalse(env.ledger.canIdleExit, "connection still open")
        XCTAssertNil(env.ledger.disconnect(1))
        XCTAssertTrue(env.ledger.canIdleExit, "idle only after connection closes")
        XCTAssertTrue(logText(env).contains("release-sweep count=0 gate=0 desired=false"))
    }

    func testSweepFailureLeavesOwnedTrueDesiredFalse() {
        let env = makeEnvironment(prepareState: { $0.saveState(gateOwned: false, desired: true) })
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.writer.failAllOff = true
        let result = env.ledger.release(for: 1)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, .gateClearFailed)
        XCTAssertEqual(result.leaseCount, 0)
        XCTAssertTrue(result.gateOwned)
        XCTAssertFalse(result.desired)
        assertState(env, owned: true, desired: false)
        XCTAssertTrue(logText(env).contains("release-sweep count=0 gate=0 desired=false result=failed"), logText(env))

        env.writer.failAllOff = false
        let retry = env.ledger.release(for: 1)
        XCTAssertTrue(retry.ok)
        assertState(env, owned: false, desired: false)
    }

    // MARK: 断连

    func testDisconnectHolderReleasesAndKeepsDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        var stateAtOff: (Bool, Bool)?
        env.writer.onSet = { on in
            guard !on, case .ok(let s, _) = env.store.loadState() else { return }
            stateAtOff = (s.gateOwned, s.desired)
        }
        let result = env.ledger.disconnect(1)
        XCTAssertEqual(result?.ok, true)
        XCTAssertEqual(result?.gateCleared, true)
        XCTAssertEqual(result?.leaseCount, 0)
        XCTAssertEqual(result?.desired, true, "disconnect must keep desired")
        XCTAssertEqual(env.writer.setCalls, [true, false])
        XCTAssertEqual(stateAtOff?.0, true, "gate_owned=true written before disconnect pmset 0")
        XCTAssertEqual(stateAtOff?.1, true, "disconnect must not clear desired on disk")
        assertState(env, owned: false, desired: true)
        XCTAssertFalse(env.ledger.isAlive(1))
        XCTAssertEqual(env.ledger.connectionCount, 0)
        XCTAssertTrue(env.ledger.canIdleExit)
        XCTAssertTrue(logText(env).contains("disconnect-release pid=100 count=0 gate=0 desired=kept"))

        // 之后的显式 hold 仍把 desired=true 保持住
        env.ledger.registerConnection(id: 2, pid: 200)
        let hold = env.ledger.hold(for: 2)
        XCTAssertTrue(hold.ok)
        XCTAssertTrue(hold.desired)
        XCTAssertEqual(env.writer.setCalls, [true, false, true])
        assertState(env, owned: true, desired: true)
    }

    func testDisconnectNonHolderIsNoOp() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        let result = env.ledger.disconnect(2)
        XCTAssertNil(result)
        XCTAssertFalse(env.ledger.isAlive(2))
        XCTAssertEqual(env.ledger.connectionCount, 1)
        XCTAssertEqual(env.writer.setCalls, [true])
        XCTAssertTrue(env.ledger.isHeld(1))
        assertState(env, owned: true, desired: true)
    }

    func testDisconnectWithMultipleHoldersOnlyLastClearsGate() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        _ = env.ledger.hold(for: 2)
        let first = env.ledger.disconnect(1)
        XCTAssertEqual(first?.ok, true)
        XCTAssertEqual(first?.leaseCount, 1)
        XCTAssertEqual(first?.gateCleared, false)
        XCTAssertEqual(first?.desired, true)
        XCTAssertEqual(env.writer.setCalls, [true])
        assertState(env, owned: true, desired: true)
        XCTAssertTrue(env.ledger.isHeld(2))

        let second = env.ledger.disconnect(2)
        XCTAssertEqual(second?.leaseCount, 0)
        XCTAssertEqual(second?.gateCleared, true)
        XCTAssertEqual(second?.desired, true)
        XCTAssertEqual(env.writer.setCalls, [true, false])
        assertState(env, owned: false, desired: true)
        XCTAssertTrue(logText(env).contains("disconnect-release pid=100 count=1 gate=1 desired=kept"))
        XCTAssertTrue(logText(env).contains("disconnect-release pid=200 count=0 gate=0 desired=kept"))
    }

    func testDisconnectUnknownConnectionIsIgnored() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        XCTAssertNil(env.ledger.disconnect(42))
        XCTAssertTrue(env.writer.setCalls.isEmpty)
    }

    func testLateRequestsFromDeadOrUnknownConnectionAreRejectedWithoutLease() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        XCTAssertTrue(env.ledger.hold(for: 1).ok)
        _ = env.ledger.disconnect(1)
        let callsAfterDisconnect = env.writer.setCalls
        let lateHold = env.ledger.hold(for: 1)
        XCTAssertFalse(lateHold.ok)
        XCTAssertEqual(lateHold.errorCode, .badRequest)
        XCTAssertFalse(lateHold.leaseHeld)
        XCTAssertEqual(lateHold.leaseCount, 0)
        XCTAssertEqual(env.writer.setCalls, callsAfterDisconnect, "late hold must not write pmset")
        XCTAssertEqual(env.ledger.hold(for: 999).errorCode, .badRequest)
        XCTAssertEqual(env.ledger.release(for: 1).errorCode, .badRequest)
        XCTAssertEqual(env.ledger.state(for: 1).errorCode, .badRequest)
        XCTAssertEqual(env.ledger.leaseCount, 0)
        assertState(env, owned: false, desired: true)
    }

    // MARK: 幂等与重开

    func testRepeatedReleaseIsIdempotent() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        let first = env.ledger.release(for: 1)
        let second = env.ledger.release(for: 1)
        let third = env.ledger.release(for: 1)
        for result in [first, second, third] {
            XCTAssertTrue(result.ok)
            XCTAssertTrue(result.gateCleared)
            XCTAssertFalse(result.gateOwned)
            XCTAssertFalse(result.desired)
            XCTAssertEqual(result.leaseCount, 0)
        }
        XCTAssertEqual(env.writer.setCalls, [true, false, false, false], "each unheld release at count=0 performs ensure-off")
        assertState(env, owned: false, desired: false)
    }

    func testHoldAfterCountReturnsToZeroWritesPmsetAgain() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        _ = env.ledger.release(for: 1)
        let hold = env.ledger.hold(for: 2)
        XCTAssertTrue(hold.ok)
        XCTAssertTrue(hold.leaseHeld)
        XCTAssertEqual(hold.leaseCount, 1)
        XCTAssertEqual(env.writer.setCalls, [true, false, true])
        assertState(env, owned: true, desired: true)
    }

    func testMultiConnectionInterleavedSequence() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        for id in [1, 2, 3, 4] { env.ledger.registerConnection(id: id, pid: Int32(100 + id)) }
        XCTAssertTrue(env.ledger.hold(for: 1).ok)                    // count=1 pmset 1
        XCTAssertTrue(env.ledger.hold(for: 2).ok)                    // count=2 no pmset
        XCTAssertEqual(env.ledger.hold(for: 1).leaseCount, 2)        // idempotent
        let release2 = env.ledger.release(for: 2)                    // count=1 no pmset
        XCTAssertEqual(release2.leaseCount, 1)
        XCTAssertTrue(release2.desired)
        XCTAssertTrue(env.ledger.hold(for: 3).ok)                    // count=2 no pmset
        XCTAssertEqual(env.ledger.release(for: 1).leaseCount, 1)     // count=1 no pmset
        let disconnect3 = env.ledger.disconnect(3)                   // count=0 pmset 0 desired kept
        XCTAssertEqual(disconnect3?.leaseCount, 0)
        XCTAssertEqual(disconnect3?.desired, true)
        assertState(env, owned: false, desired: true)
        let hold4 = env.ledger.hold(for: 4)                          // count=1 pmset 1 desired true
        XCTAssertTrue(hold4.ok)
        XCTAssertTrue(hold4.desired)
        let release4 = env.ledger.release(for: 4)                    // count=0 pmset 0 desired false
        XCTAssertTrue(release4.gateCleared)
        XCTAssertFalse(release4.desired)
        XCTAssertEqual(env.writer.setCalls, [true, false, true, false])
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.ledger.leaseCount, 0)
    }

    func testSecondHolderHoldRewritesDesiredTrueInState() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        _ = env.ledger.hold(for: 1)
        // 模拟外部把 state 改成 desired=false（不应发生，但持租约期间再 hold 必须确保 desired=true）
        let dict: [String: Any] = ["gate_owned": true, "desired": false, "updated_at": "2026-12-29T00:00:00Z"]
        let data = try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try! data.write(to: URL(fileURLWithPath: env.statePath))
        let result = env.ledger.hold(for: 2)
        XCTAssertTrue(result.ok)
        XCTAssertTrue(result.desired)
        assertState(env, owned: true, desired: true)
    }

    // MARK: state 操作

    func testStateReflectsActualGateAndFallsBackToKnownValue() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let initial = env.ledger.state(for: 1)
        XCTAssertTrue(initial.ok)
        XCTAssertFalse(initial.leaseHeld)
        XCTAssertEqual(initial.leaseCount, 0)
        XCTAssertFalse(initial.gateOn)
        XCTAssertFalse(initial.gateOwned)
        XCTAssertFalse(initial.desired)
        XCTAssertGreaterThanOrEqual(env.writer.reads, 1, "state op must read actual pmset gate")

        _ = env.ledger.hold(for: 1)
        let held = env.ledger.state(for: 1)
        XCTAssertTrue(held.leaseHeld)
        XCTAssertEqual(held.leaseCount, 1)
        XCTAssertTrue(held.gateOn)
        XCTAssertTrue(held.gateOwned)
        XCTAssertTrue(held.desired)

        // pmset -g 读失败 → 取已知值（hold 后为 true）
        env.writer.failReads = true
        let fallback = env.ledger.state(for: 1)
        XCTAssertTrue(fallback.gateOn)
        env.writer.failReads = false
        // 读成功且外部已把闸关掉 → 如实报 false
        env.writer.gateOn = false
        let external = env.ledger.state(for: 1)
        XCTAssertFalse(external.gateOn)
        XCTAssertTrue(external.leaseHeld)
    }

    // MARK: SIGTERM

    func testSignalShutdownClearsGateKeepsDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        let outcome = env.ledger.shutdownForSignal()
        XCTAssertEqual(outcome.leaseCount, 1)
        XCTAssertEqual(outcome.gateOwnedBefore, true)
        XCTAssertEqual(outcome.gateOwnedAfter, false)
        XCTAssertEqual(outcome.gateCleared, true)
        XCTAssertEqual(outcome.desired, true)
        XCTAssertEqual(env.writer.setCalls, [true, false])
        assertState(env, owned: false, desired: true)
        XCTAssertEqual(env.ledger.leaseCount, 0)
        XCTAssertTrue(logText(env).contains("sigterm count=1 owned=true gate=0 desired=kept"), logText(env))

        env.ledger.registerConnection(id: 2, pid: 200)
        env.ledger.registerConnection(id: 3, pid: 300)
        let hold = env.ledger.hold(for: 2)
        XCTAssertTrue(hold.ok)
        XCTAssertTrue(env.ledger.hold(for: 3).desired)
        XCTAssertEqual(env.writer.setCalls, [true, false, true])
    }

    func testSignalShutdownWhenIdleKeepsDesiredAndDoesNotTouchGate() {
        let env = makeEnvironment(prepareState: { $0.saveState(gateOwned: false, desired: true) })
        _ = env.ledger.reconcile()
        let outcome = env.ledger.shutdownForSignal()
        XCTAssertEqual(outcome.leaseCount, 0)
        XCTAssertEqual(outcome.gateCleared, false)
        XCTAssertEqual(outcome.desired, true)
        XCTAssertTrue(env.writer.setCalls.isEmpty)
        assertState(env, owned: false, desired: true)
        XCTAssertTrue(logText(env).contains("sigterm count=0 owned=false gate=0 desired=kept"))
    }

    func testSignalShutdownFailureKeepsOwnedAndDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        env.writer.failAllOff = true
        let outcome = env.ledger.shutdownForSignal()
        XCTAssertEqual(outcome.gateOwnedAfter, true)
        XCTAssertEqual(outcome.gateCleared, false)
        XCTAssertEqual(outcome.desired, true)
        XCTAssertEqual(env.writer.setCalls, [true, false])
        assertState(env, owned: true, desired: true)
        XCTAssertTrue(logText(env).contains("sigterm count=1 owned=true gate=1 desired=kept result=failed"))
    }

    // MARK: 私有辅助

    func testForceRemoveConnectionKeepsCountConsistent() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        _ = env.ledger.hold(for: 1)
        env.ledger.forceRemoveConnection(1)
        XCTAssertEqual(env.ledger.leaseCount, 0)
        XCTAssertFalse(env.ledger.isAlive(1))
    }
}
