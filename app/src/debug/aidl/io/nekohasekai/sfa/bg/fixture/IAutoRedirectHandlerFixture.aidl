package io.nekohasekai.sfa.bg.fixture;

import io.nekohasekai.sfa.bg.IAutoRedirectHandler;

interface IAutoRedirectHandlerFixture {
    int getPid();
    IAutoRedirectHandler getHandler();
    String getLastLog();
    boolean transferredDescriptorsClosed();
    int closedSockets();
    String getFailure();
    void close();
}
