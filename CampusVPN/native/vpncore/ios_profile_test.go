package main

import "testing"

func TestIOSLifecycle(t *testing.T) {
	id := newNativeSession()
	profile := []byte(`{"platformVersion":"17.0","appName":"GDAG","appVersion":"0.2.0","language":"zh-CN","process":{"Name":"GoldenAge","Path":"/app/GoldenAge","Platform":"iOS","Version":"0.2.0","TrustStatus":"UNVERIFIED"}}`)
	if setNativeProfile(id, profile) != stateIdle {
		t.Fatal("iOS profile rejected")
	}
	if connectNative(id, nil) != stateInvalid {
		t.Fatal("empty ticket accepted")
	}
	if _, ok := proxyNative(id); ok {
		t.Fatal("proxy available before authentication")
	}
	closeNative(id)
	if releaseNative(id) != stateClosed || statusNative(id) != stateInvalid {
		t.Fatal("released handle still accessible")
	}
}
