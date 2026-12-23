package main

import "C"
import "unsafe"

//export VpnCreate
func VpnCreate() C.longlong { return C.longlong(newNativeSession()) }

//export VpnSetProfile
func VpnSetProfile(id C.longlong, data *C.char, length C.int) C.int {
	if data == nil || length < 1 || length > 2048 {
		return stateInvalid
	}
	return C.int(setNativeProfile(uint64(id), unsafe.Slice((*byte)(unsafe.Pointer(data)), int(length))))
}

//export VpnConnect
func VpnConnect(id C.longlong, ticket *C.char, length C.int) C.int {
	if ticket == nil || length < 1 || length > 8192 {
		return stateInvalid
	}
	return C.int(connectNative(uint64(id), unsafe.Slice((*byte)(unsafe.Pointer(ticket)), int(length))))
}

//export VpnCancel
func VpnCancel(id C.longlong) C.int { return C.int(closeNative(uint64(id))) }

//export VpnRelease
func VpnRelease(id C.longlong) C.int { return C.int(releaseNative(uint64(id))) }

//export VpnStatus
func VpnStatus(id C.longlong) C.int { return C.int(statusNative(uint64(id))) }

//export VpnRefreshNodes
func VpnRefreshNodes(id C.longlong) C.int { return C.int(refreshNative(uint64(id))) }

//export VpnFailureStage
func VpnFailureStage(id C.longlong, out *C.char, capacity C.int) C.int {
	return copyResult(out, capacity, failureNative(uint64(id)))
}

//export VpnProxyInfo
func VpnProxyInfo(id C.longlong, out *C.char, capacity C.int) C.int {
	value, _ := proxyNative(uint64(id))
	return copyResult(out, capacity, value)
}

func copyResult(out *C.char, capacity C.int, value string) C.int {
	if out == nil || len(value) >= int(capacity) {
		return 0
	}
	return C.int(copy(unsafe.Slice((*byte)(unsafe.Pointer(out)), len(value)), value))
}
