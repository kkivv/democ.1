#pragma once
long long VpnCreate(void);
int VpnSetProfile(long long, char *, int);
int VpnConnect(long long, char *, int);
int VpnProxyInfo(long long, char *, int);
int VpnFailureStage(long long, char *, int);
int VpnCancel(long long);
int VpnRelease(long long);
