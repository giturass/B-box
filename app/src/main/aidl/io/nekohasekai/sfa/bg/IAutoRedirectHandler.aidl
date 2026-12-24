package io.nekohasekai.sfa.bg;

import android.os.ParcelFileDescriptor;

interface IAutoRedirectHandler {
    // Transaction 0 (retired per-flow callback) must not be reused.
    oneway void writeLog(int level, String message) = 1;
    ParcelFileDescriptor getRedirectListener() = 2;
    ParcelFileDescriptor getRouteAddressSet() = 3;
    ParcelFileDescriptor getJudgeFlowSocket() = 4;
    ParcelFileDescriptor getRedirectPacket() = 5;
}
