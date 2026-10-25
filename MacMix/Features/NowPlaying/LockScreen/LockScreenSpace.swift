//
//  LockScreenSpace.swift
//  MacMix
//

import AppKit
import Darwin

/// Places windows above the lock screen by moving them into a private SkyLight
/// space at the level the system uses for notifications while locked.
///
/// A high window level alone is not enough: the finished lock screen covers it.
/// Every symbol is resolved at runtime. When one is missing on a macOS release,
/// `LockScreenSpace.make()` returns nil and the lock screen card stays hidden.
@MainActor
final class LockScreenSpace {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    // These return void.
    private typealias SpaceDestroy = @convention(c) (Int32, UInt64) -> Void
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias SpacesVisibility = @convention(c) (Int32, CFArray) -> Void
    private typealias WindowsInSpaces = @convention(c) (Int32, CFArray, CFArray) -> Void

    private struct Functions {
        let mainConnectionID: MainConnectionID
        let spaceCreate: SpaceCreate
        let spaceDestroy: SpaceDestroy
        let spaceSetAbsoluteLevel: SpaceSetAbsoluteLevel
        let showSpaces: SpacesVisibility
        let hideSpaces: SpacesVisibility
        let addWindowsToSpaces: WindowsInSpaces
        let removeWindowsFromSpaces: WindowsInSpaces
        let lockScreenLevel: Int32
    }

    /// `kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock` when the symbol is missing.
    private static let fallbackLockScreenLevel: Int32 = 400

    private static let functions: Functions? = loadFunctions()

    private let functions: Functions
    private let connection: Int32
    private var space: UInt64 = 0

    static func make() -> LockScreenSpace? {
        guard let functions else {
            DiagnosticLog.shared.record("lock_screen", "skylight_unavailable", level: "error")
            return nil
        }
        return LockScreenSpace(functions: functions)
    }

    private init(functions: Functions) {
        self.functions = functions
        connection = functions.mainConnectionID()
    }

    /// Moves `window` into the lock screen space, creating the space on first use.
    /// The window must already be ordered in, or it belongs to no space to move from.
    func add(_ window: NSWindow) {
        if space == 0, !createSpace() {
            return
        }
        functions.addWindowsToSpaces(
            connection,
            [NSNumber(value: window.windowNumber)] as CFArray,
            [NSNumber(value: space)] as CFArray
        )
    }

    func remove(_ window: NSWindow) {
        guard space != 0 else {
            return
        }
        functions.removeWindowsFromSpaces(
            connection,
            [NSNumber(value: window.windowNumber)] as CFArray,
            [NSNumber(value: space)] as CFArray
        )
    }

    /// Hides and destroys the space so nothing outlives the lock screen.
    func tearDown() {
        guard space != 0 else {
            return
        }
        let spaces = [NSNumber(value: space)] as CFArray
        functions.hideSpaces(connection, spaces)
        functions.spaceDestroy(connection, space)
        space = 0
    }

    private func createSpace() -> Bool {
        let created = functions.spaceCreate(connection, 1, nil)
        guard created != 0 else {
            DiagnosticLog.shared.record("lock_screen", "space_create_failed", level: "error")
            return false
        }
        functions.spaceSetAbsoluteLevel(connection, created, functions.lockScreenLevel)
        functions.showSpaces(connection, [NSNumber(value: created)] as CFArray)
        space = created
        return true
    }

    private static func loadFunctions() -> Functions? {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
            RTLD_NOW
        ) else {
            return nil
        }

        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }

        guard let mainConnectionID = symbol("SLSMainConnectionID", as: MainConnectionID.self),
              let spaceCreate = symbol("SLSSpaceCreate", as: SpaceCreate.self),
              let spaceDestroy = symbol("SLSSpaceDestroy", as: SpaceDestroy.self),
              let spaceSetAbsoluteLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SpaceSetAbsoluteLevel.self),
              let showSpaces = symbol("SLSShowSpaces", as: SpacesVisibility.self),
              let hideSpaces = symbol("SLSHideSpaces", as: SpacesVisibility.self),
              let addWindowsToSpaces = symbol("SLSAddWindowsToSpaces", as: WindowsInSpaces.self),
              let removeWindowsFromSpaces = symbol("SLSRemoveWindowsFromSpaces", as: WindowsInSpaces.self) else {
            return nil
        }

        let lockScreenLevel = dlsym(handle, "kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock")
            .map { $0.assumingMemoryBound(to: Int32.self).pointee }
            ?? fallbackLockScreenLevel

        return Functions(
            mainConnectionID: mainConnectionID,
            spaceCreate: spaceCreate,
            spaceDestroy: spaceDestroy,
            spaceSetAbsoluteLevel: spaceSetAbsoluteLevel,
            showSpaces: showSpaces,
            hideSpaces: hideSpaces,
            addWindowsToSpaces: addWindowsToSpaces,
            removeWindowsFromSpaces: removeWindowsFromSpaces,
            lockScreenLevel: lockScreenLevel
        )
    }
}
