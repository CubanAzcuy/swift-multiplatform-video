/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// Modified for SwiftMultiplatform: libmpv's functions as a table, filled from the library at run time, or by a test with functions of its own.
#if os(Linux) || os(macOS)
import CMpv
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

struct MpvAPI {
    let clientAPIVersion: @convention(c) () -> CUnsignedLong
    let create: @convention(c) () -> OpaquePointer?
    let initialize: @convention(c) (OpaquePointer?) -> Int32
    let terminateDestroy: @convention(c) (OpaquePointer?) -> Void
    let setOptionString: @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
    let commandAsync: @convention(c) (OpaquePointer?, UInt64, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32
    let observeProperty: @convention(c) (OpaquePointer?, UInt64, UnsafePointer<CChar>?, mpv_format) -> Int32
    let unobserveProperty: @convention(c) (OpaquePointer?, UInt64) -> Int32
    let waitEvent: @convention(c) (OpaquePointer?, Double) -> UnsafeMutablePointer<mpv_event>?
    let wakeup: @convention(c) (OpaquePointer?) -> Void
    let errorString: @convention(c) (Int32) -> UnsafePointer<CChar>?
    let renderContextCreate: @convention(c) (UnsafeMutablePointer<OpaquePointer?>?, OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> Int32
    let renderContextSetUpdateCallback: @convention(c) (OpaquePointer?, (@convention(c) (UnsafeMutableRawPointer?) -> Void)?, UnsafeMutableRawPointer?) -> Void
    let renderContextUpdate: @convention(c) (OpaquePointer?) -> UInt64
    let renderContextRender: @convention(c) (OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> Int32
    let renderContextFree: @convention(c) (OpaquePointer?) -> Void
}

extension MpvAPI {
    #if os(Linux)
    static let libraryName = "libmpv.so.2"
    #else
    static let libraryName = "libmpv.2.dylib"
    #endif
    /// The system's libmpv, or the one the app ships where its programs look; nil when there is none.
    static let shared: MpvAPI? = load(libraryName)

    static func load(_ name: String) -> MpvAPI? {
        guard let library = dlopen(name, RTLD_NOW) else { return nil }
        // The table's types are those of major version 2.
        guard let api = MpvAPI(symbols: { dlsym(library, $0) }), api.clientAPIVersion() >> 16 == 2 else { dlclose(library); return nil }
        return api
    }

    /// nil when a function is missing.
    init?(symbols: (String) -> UnsafeMutableRawPointer?) {
        guard let version: @convention(c) () -> CUnsignedLong = Self.function("mpv_client_api_version", symbols),
              let create: @convention(c) () -> OpaquePointer? = Self.function("mpv_create", symbols),
              let initialize: @convention(c) (OpaquePointer?) -> Int32 = Self.function("mpv_initialize", symbols),
              let destroy: @convention(c) (OpaquePointer?) -> Void = Self.function("mpv_terminate_destroy", symbols),
              let option: @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32 = Self.function("mpv_set_option_string", symbols),
              let command: @convention(c) (OpaquePointer?, UInt64, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32 = Self.function("mpv_command_async", symbols),
              let observe: @convention(c) (OpaquePointer?, UInt64, UnsafePointer<CChar>?, mpv_format) -> Int32 = Self.function("mpv_observe_property", symbols),
              let unobserve: @convention(c) (OpaquePointer?, UInt64) -> Int32 = Self.function("mpv_unobserve_property", symbols),
              let wait: @convention(c) (OpaquePointer?, Double) -> UnsafeMutablePointer<mpv_event>? = Self.function("mpv_wait_event", symbols),
              let wakeup: @convention(c) (OpaquePointer?) -> Void = Self.function("mpv_wakeup", symbols),
              let error: @convention(c) (Int32) -> UnsafePointer<CChar>? = Self.function("mpv_error_string", symbols),
              let renderCreate: @convention(c) (UnsafeMutablePointer<OpaquePointer?>?, OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> Int32
                = Self.function("mpv_render_context_create", symbols),
              let callback: @convention(c) (OpaquePointer?, (@convention(c) (UnsafeMutableRawPointer?) -> Void)?, UnsafeMutableRawPointer?) -> Void
                = Self.function("mpv_render_context_set_update_callback", symbols),
              let update: @convention(c) (OpaquePointer?) -> UInt64 = Self.function("mpv_render_context_update", symbols),
              let render: @convention(c) (OpaquePointer?, UnsafeMutablePointer<mpv_render_param>?) -> Int32 = Self.function("mpv_render_context_render", symbols),
              let free: @convention(c) (OpaquePointer?) -> Void = Self.function("mpv_render_context_free", symbols)
        else { return nil }
        self.init(clientAPIVersion: version, create: create, initialize: initialize, terminateDestroy: destroy, setOptionString: option,
                  commandAsync: command, observeProperty: observe, unobserveProperty: unobserve, waitEvent: wait, wakeup: wakeup, errorString: error,
                  renderContextCreate: renderCreate, renderContextSetUpdateCallback: callback, renderContextUpdate: update,
                  renderContextRender: render, renderContextFree: free)
    }
    private static func function<T>(_ name: String, _ symbols: (String) -> UnsafeMutableRawPointer?) -> T? {
        symbols(name).map { unsafeBitCast($0, to: T.self) }
    }
}
#endif
