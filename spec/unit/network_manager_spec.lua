describe("network_manager module", function()
    local Device
    local turn_on_wifi_called
    local turn_off_wifi_called
    local obtain_ip_called
    local release_ip_called

    local function clearState()
        G_reader_settings:saveSetting("auto_restore_wifi", true)
        turn_on_wifi_called = 0
        turn_off_wifi_called = 0
        obtain_ip_called = 0
        release_ip_called = 0
    end

    setup(function()
        require("commonrequire")
        Device = require("device")
        function Device:initNetworkManager(NetworkMgr)
            function NetworkMgr:turnOnWifi(callback)
                turn_on_wifi_called = turn_on_wifi_called + 1
                if callback then
                    callback()
                end
            end
            function NetworkMgr:turnOffWifi(callback)
                turn_off_wifi_called = turn_off_wifi_called + 1
                if callback then
                    callback()
                end
            end
            function NetworkMgr:obtainIP(callback)
                obtain_ip_called = obtain_ip_called + 1
                if callback then
                    callback()
                end
            end
            function NetworkMgr:releaseIP(callback)
                release_ip_called = release_ip_called + 1
                if callback then
                    callback()
                end
            end
            function NetworkMgr:restoreWifiAsync()
                self:turnOnWifi()
                self:obtainIP()
            end
        end
        function Device:hasWifiRestore()
            return true
        end
    end)

    it("should restore wifi in init if wifi was on", function()
        package.loaded["ui/network/manager"] = nil
        clearState()
        G_reader_settings:saveSetting("wifi_was_on", true)
        local network_manager = require("ui/network/manager") --luacheck: ignore
        assert.is.same(turn_on_wifi_called, 1)
        assert.is.same(turn_off_wifi_called, 0)
        assert.is.same(obtain_ip_called, 1)
        assert.is.same(release_ip_called, 0)
    end)

    it("should not restore wifi in init if wifi was off", function()
        package.loaded["ui/network/manager"] = nil
        clearState()
        G_reader_settings:saveSetting("wifi_was_on", false)
        local network_manager = require("ui/network/manager") --luacheck: ignore
        assert.is.same(turn_on_wifi_called, 0)
        assert.is.same(turn_off_wifi_called, 0)
        assert.is.same(obtain_ip_called, 0)
        assert.is.same(release_ip_called, 0)
    end)

    teardown(function()
        function Device:initNetworkManager() end
        function Device:hasWifiRestore() return false end
        package.loaded["ui/network/manager"] = nil
    end)
end)

describe("NetworkMgr:hasLeaseForCurrentNetwork", function()
    local NetworkMgr

    setup(function()
        require("commonrequire")
        local Device = require("device")
        function Device:initNetworkManager(mgr)
            -- Minimal stubs so manager.lua initialises without errors.
            function mgr:turnOnWifi() end
            function mgr:turnOffWifi() end
            function mgr:obtainIP() end
            function mgr:releaseIP() end
            function mgr:restoreWifiAsync() end
        end
        function Device:hasWifiRestore() return false end
    end)

    before_each(function()
        package.loaded["ui/network/manager"] = nil
        G_reader_settings:saveSetting("wifi_was_on", false)
        NetworkMgr = require("ui/network/manager")
    end)

    after_each(function()
        package.loaded["ui/network/manager"] = nil
    end)

    it("returns false when not connected", function()
        -- Override isConnected so we don't need a real interface.
        function NetworkMgr:isConnected() return false end
        assert.is_false(NetworkMgr:hasLeaseForCurrentNetwork())
    end)

    it("returns true when backend cannot report an SSID (non-wpa_supplicant platforms)", function()
        function NetworkMgr:isConnected() return true end
        -- getCurrentNetwork() is a no-op stub that returns nil on non-Kobo builds.
        function NetworkMgr:getCurrentNetwork() return nil end
        assert.is_true(NetworkMgr:hasLeaseForCurrentNetwork())
    end)

    it("returns true when connected and lease matches the current SSID (no churn)", function()
        function NetworkMgr:isConnected() return true end
        function NetworkMgr:getCurrentNetwork() return {ssid = "HomeNet"} end
        NetworkMgr.lease_ssid = "HomeNet"
        assert.is_true(NetworkMgr:hasLeaseForCurrentNetwork())
    end)

    it("returns false when lease_ssid differs from current SSID (stale lease)", function()
        function NetworkMgr:isConnected() return true end
        function NetworkMgr:getCurrentNetwork() return {ssid = "OfficeNet"} end
        NetworkMgr.lease_ssid = "HomeNet"   -- still holds the lease from the old network
        assert.is_false(NetworkMgr:hasLeaseForCurrentNetwork())
    end)

    it("returns false when lease_ssid is nil even though a SSID is reported", function()
        function NetworkMgr:isConnected() return true end
        function NetworkMgr:getCurrentNetwork() return {ssid = "SomeNet"} end
        NetworkMgr.lease_ssid = nil
        assert.is_false(NetworkMgr:hasLeaseForCurrentNetwork())
    end)

    teardown(function()
        local Device = require("device")
        function Device:initNetworkManager() end
        function Device:hasWifiRestore() return false end
        package.loaded["ui/network/manager"] = nil
    end)
end)

describe("NetworkMgr pending_connection lifecycle", function()
    local NetworkMgr, time
    local real_init_nm, real_has_wifi_restore

    setup(function()
        require("commonrequire")
        time = require("ui/time")
        local Device = require("device")
        -- Capture, don't assume: Device is a process-wide singleton shared with every other spec.
        real_init_nm = Device.initNetworkManager
        real_has_wifi_restore = Device.hasWifiRestore
        function Device:initNetworkManager(mgr)
            function mgr:turnOnWifi() end
            function mgr:turnOffWifi() end
            function mgr:obtainIP() end
            function mgr:releaseIP() end
            function mgr:restoreWifiAsync() end
        end
        function Device:hasWifiRestore() return false end
    end)

    before_each(function()
        package.loaded["ui/network/manager"] = nil
        G_reader_settings:saveSetting("wifi_was_on", false)
        NetworkMgr = require("ui/network/manager")
    end)

    after_each(function()
        package.loaded["ui/network/manager"] = nil
    end)

    it("reports no live connection when the flag is down", function()
        NetworkMgr:clearPendingConnection()
        assert.is_false(NetworkMgr:hasLivePendingConnection())
    end)

    it("reports a live connection right after the flag is raised", function()
        NetworkMgr:raisePendingConnection()
        assert.is_true(NetworkMgr:hasLivePendingConnection())
        assert.is_not_nil(NetworkMgr.pending_connection_since)
    end)

    it("expires a stale flag so later attempts aren't swallowed", function()
        NetworkMgr:raisePendingConnection()
        -- Pretend the attempt that raised it died without ever clearing it.
        NetworkMgr.pending_connection_since = time.now() - time.s(120)
        assert.is_false(NetworkMgr:hasLivePendingConnection())
        -- ...and the flag itself is cleaned up, so requestToTurnOnWifi won't return EBUSY.
        assert.is_false(NetworkMgr.pending_connection)
        assert.is_nil(NetworkMgr.pending_connection_since)
    end)

    it("clears the timestamp along with the flag", function()
        NetworkMgr:raisePendingConnection()
        NetworkMgr:clearPendingConnection()
        assert.is_false(NetworkMgr.pending_connection)
        assert.is_nil(NetworkMgr.pending_connection_since)
    end)

    it("does not expire the flag while a connectivity check is still ticking", function()
        -- A ticking check proves the attempt is alive, however old the flag is; expiring it here
        -- would re-allow the concurrent attempt the flag exists to prevent.
        NetworkMgr:raisePendingConnection()
        NetworkMgr.pending_connection_since = time.now() - time.s(120)
        NetworkMgr.pending_connectivity_check = true
        assert.is_true(NetworkMgr:hasLivePendingConnection())
        assert.is_true(NetworkMgr.pending_connection)
        NetworkMgr.pending_connectivity_check = false
    end)

    teardown(function()
        local Device = require("device")
        Device.initNetworkManager = real_init_nm
        Device.hasWifiRestore = real_has_wifi_restore
        package.loaded["ui/network/manager"] = nil
    end)
end)

describe("NetworkMgr input deferral", function()
    local NetworkMgr, UIManager
    local real_init_nm, real_has_wifi_restore, real_next_tick, real_handle_input
    local dispatched

    local function gesture(ges) return {handler = "onGesture", args = {n = 1, {ges = ges}}} end
    local function key(name) return {handler = "onKeyPress", args = {n = 1, name}} end

    setup(function()
        require("commonrequire")
        UIManager = require("ui/uimanager")
        local Device = require("device")
        real_init_nm = Device.initNetworkManager
        real_has_wifi_restore = Device.hasWifiRestore
        real_next_tick, real_handle_input = UIManager.nextTick, UIManager.handleInputEvent
        function Device:initNetworkManager(mgr)
            function mgr:turnOnWifi() end
            function mgr:turnOffWifi() end
            function mgr:obtainIP() end
            function mgr:releaseIP() end
            function mgr:restoreWifiAsync() end
        end
        function Device:hasWifiRestore() return false end
    end)

    before_each(function()
        package.loaded["ui/network/manager"] = nil
        G_reader_settings:saveSetting("wifi_was_on", false)
        NetworkMgr = require("ui/network/manager")
        dispatched = {}
        -- Run the replay closure inline so we can assert on it, and capture the dispatch order.
        UIManager.nextTick = function(_self, action) action() end
        UIManager.handleInputEvent = function(_self, ev) table.insert(dispatched, ev) end
    end)

    after_each(function()
        UIManager.nextTick, UIManager.handleInputEvent = real_next_tick, real_handle_input
        UIManager:quit()
        package.loaded["ui/network/manager"] = nil
    end)

    it("stashes non-gesture input and drops the cancel tap", function()
        function NetworkMgr:_pollInput() return {key("Power"), gesture("tap")} end
        assert.is_true(NetworkMgr:userRequestedAbort())
        assert.is.same(1, #NetworkMgr.deferred_input_events)
        assert.is.same("onKeyPress", NetworkMgr.deferred_input_events[1].handler)
    end)

    it("drops stale gestures rather than replaying them", function()
        -- Their coordinates and timestamps are stale by replay time, and the widget stack has moved.
        function NetworkMgr:_pollInput() return {gesture("swipe"), gesture("hold")} end
        assert.is_false(NetworkMgr:userRequestedAbort())
        assert.is_nil(NetworkMgr.deferred_input_events)
    end)

    it("replays stashed events in arrival order, then clears the stash", function()
        function NetworkMgr:_pollInput() return {key("Power"), key("Home")} end
        NetworkMgr:userRequestedAbort()
        NetworkMgr:replayDeferredInput()

        assert.is.same(2, #dispatched)
        assert.is.same("Power", dispatched[1].args[1])
        assert.is.same("Home", dispatched[2].args[1])
        assert.is_nil(NetworkMgr.deferred_input_events)
    end)

    it("replays nothing when nothing was stashed", function()
        NetworkMgr:replayDeferredInput()
        assert.is.same(0, #dispatched)
    end)

    it("bounds how much it is willing to stash", function()
        local batch = {}
        for i = 1, 40 do
            batch[i] = key("Key" .. i)
        end
        function NetworkMgr:_pollInput() return batch end
        NetworkMgr:userRequestedAbort()
        -- MAX_DEFERRED_INPUT_EVENTS: replaying an unbounded backlog would be worse than dropping it.
        assert.is.same(32, #NetworkMgr.deferred_input_events)
    end)

    it("keeps an existing stash when dropping queued taps", function()
        -- discardQueuedTaps runs once per candidate AP, so it must not wipe what earlier polls
        -- stashed, or a Power press would be lost partway through the walk.
        function NetworkMgr:_pollInput() return {key("Power")} end
        NetworkMgr:userRequestedAbort()
        assert.is.same(1, #NetworkMgr.deferred_input_events)

        function NetworkMgr:_pollInput() return {gesture("tap")} end
        NetworkMgr:discardQueuedTaps()
        assert.is.same(1, #NetworkMgr.deferred_input_events)
    end)

    teardown(function()
        local Device = require("device")
        Device.initNetworkManager = real_init_nm
        Device.hasWifiRestore = real_has_wifi_restore
        package.loaded["ui/network/manager"] = nil
    end)
end)

describe("NetworkMgr:reconnectOrShowNetworkMenu", function()
    local NetworkMgr, UIManager, time
    local shown, auth_calls, obtain_ip_calls
    local real_show, real_close, real_force_repaint, real_now
    local real_has_wifi_manager, real_has_wifi_restore, real_init_nm
    -- Virtual clock, so we can exercise the wall-clock budget without actually waiting.
    local fake_clock

    setup(function()
        require("commonrequire")
        UIManager = require("ui/uimanager")
        time = require("ui/time")
        local Device = require("device")
        -- Capture the originals up front: Device and UIManager are process-wide singletons, so
        -- anything we don't put back leaks into every later spec.
        real_init_nm = Device.initNetworkManager
        real_has_wifi_restore = Device.hasWifiRestore
        real_has_wifi_manager = Device.hasWifiManager
        real_show, real_close, real_force_repaint = UIManager.show, UIManager.close, UIManager.forceRePaint
        real_now = time.now

        function Device:initNetworkManager(mgr)
            function mgr:turnOnWifi() end
            function mgr:turnOffWifi() end
            function mgr:releaseIP() end
            function mgr:restoreWifiAsync() end
        end
        function Device:hasWifiRestore() return false end
        function Device:hasWifiManager() return true end
    end)

    before_each(function()
        package.loaded["ui/network/manager"] = nil
        G_reader_settings:saveSetting("wifi_was_on", false)
        NetworkMgr = require("ui/network/manager")

        shown, auth_calls, obtain_ip_calls = {}, 0, 0
        fake_clock = time.s(1000)

        -- Don't actually paint anything, just record what we'd have told the user.
        UIManager.show = function(_self, widget) table.insert(shown, widget and widget.text or "") end
        UIManager.close = function() end
        UIManager.forceRePaint = function() end
        time.now = function() return fake_clock end

        -- Stub input at the lowest level (rather than userRequestedAbort itself) so the real
        -- abort/deferral logic stays under test, without touching the actual evdev.
        function NetworkMgr:_pollInput() return nil end
        function NetworkMgr:resetInputState() end
        function NetworkMgr:getConfiguredNetworks() return {} end
        function NetworkMgr:getCurrentNetwork() return nil end
        function NetworkMgr:obtainIP() obtain_ip_calls = obtain_ip_calls + 1 end
    end)

    after_each(function()
        UIManager.show, UIManager.close, UIManager.forceRePaint = real_show, real_close, real_force_repaint
        time.now = real_now
        -- NetworkMgr:init() and the InfoMessages built by the code under test schedule real tasks,
        -- stamped with our frozen clock; don't leave them in the queue for the next spec.
        UIManager:quit()
        package.loaded["ui/network/manager"] = nil
    end)

    local function wasShown(needle)
        for _, text in ipairs(shown) do
            if type(text) == "string" and text:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    it("gives up immediately when no networks are in range", function()
        local scans = 0
        function NetworkMgr:getNetworkList()
            scans = scans + 1
            return {}
        end
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            return false, "should not be reached"
        end

        assert.is_false(NetworkMgr:reconnectOrShowNetworkMenu(nil, true))
        -- One scan, plus the historical rescan-on-empty workaround for #4387.
        assert.is.same(2, scans)
        assert.is.same(0, auth_calls)
        assert.is.same(0, obtain_ip_calls)
        assert.is_true(wasShown("No Wi-Fi networks found."))
    end)

    it("bounds the total time spent authenticating across saved networks", function()
        function NetworkMgr:getNetworkList()
            local list = {}
            for i = 1, 5 do
                table.insert(list, {
                    ssid = "net" .. i,
                    signal_quality = 50,
                    flags = "[WPA2-PSK-CCMP][ESS]",
                    password = "hunter2",
                })
            end
            return list
        end
        -- Every AP burns 8s and fails, as an unreachable saved network would.
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            fake_clock = fake_clock + time.s(8)
            return false, "Timed out"
        end

        assert.is_false(NetworkMgr:reconnectOrShowNetworkMenu(nil, false))
        -- 20s budget / 8s per AP: we stop after the third instead of walking all five.
        assert.is.same(3, auth_calls)
        assert.is.same(0, obtain_ip_calls)
    end)

    it("stops walking saved networks as soon as one connects", function()
        function NetworkMgr:getNetworkList()
            return {
                {ssid = "near", signal_quality = 90, flags = "[WPA2-PSK-CCMP][ESS]", password = "a"},
                {ssid = "far", signal_quality = 10, flags = "[WPA2-PSK-CCMP][ESS]", password = "b"},
            }
        end
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            return true, "Authenticated"
        end

        assert.is_true(NetworkMgr:reconnectOrShowNetworkMenu(nil, false))
        assert.is.same(1, auth_calls)
        assert.is.same(1, obtain_ip_calls)
        -- Sorted by signal quality, so the strongest AP is the one we land on.
        assert.is.same("near", NetworkMgr.lease_ssid)
    end)

    it("aborts without showing the AP list when the user taps to cancel", function()
        function NetworkMgr:getNetworkList()
            return {
                {ssid = "net1", signal_quality = 50, flags = "[WPA2-PSK-CCMP][ESS]", password = "a"},
                {ssid = "net2", signal_quality = 40, flags = "[WPA2-PSK-CCMP][ESS]", password = "b"},
            }
        end
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            return false, "Timed out"
        end
        -- Nothing for the pre-drain, a tap afterwards: this also pins that input arriving *before*
        -- we start is discarded (it's the tap that got us here) rather than read as a cancel.
        local tap = {handler = "onGesture", args = {n = 1, {ges = "tap"}}}
        local abort_polls = 0
        function NetworkMgr:_pollInput()
            abort_polls = abort_polls + 1
            return abort_polls > 1 and {tap} or nil
        end

        -- Interactive, so without the abort we'd have popped the AP list up.
        assert.is_false(NetworkMgr:reconnectOrShowNetworkMenu(nil, true))
        assert.is.same(1, auth_calls)
        assert.is.same(0, obtain_ip_calls)
        assert.is.same(2, abort_polls)
        assert.is_true(wasShown("Canceled"))
    end)

    it("honors an abort reported by authenticateNetwork itself", function()
        -- Regression: authenticateNetwork polls for the cancel and *consumes* the tap, so polling
        -- again here finds nothing. The abort has to come back as a third return value, or we'd
        -- just carry on to the next saved network and the cancel would only skip one AP.
        function NetworkMgr:getNetworkList()
            return {
                {ssid = "net1", signal_quality = 50, flags = "[WPA2-PSK-CCMP][ESS]", password = "a"},
                {ssid = "net2", signal_quality = 40, flags = "[WPA2-PSK-CCMP][ESS]", password = "b"},
            }
        end
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            return false, "Canceled", true   -- third value: aborted
        end
        -- Nothing left in the input queue for us to find (_pollInput returns nil by default).

        assert.is_false(NetworkMgr:reconnectOrShowNetworkMenu(nil, true))
        assert.is.same(1, auth_calls)   -- stopped; did NOT walk on to net2
        assert.is.same(0, obtain_ip_calls)
    end)

    it("does not bail on an empty scan when there are configured networks", function()
        -- Both scans can come up empty simply because the interface wasn't up yet, so saved networks
        -- still get a (shortened) grace period rather than an immediate "no networks" verdict.
        function NetworkMgr:getNetworkList() return {} end
        function NetworkMgr:getConfiguredNetworks() return {{ssid = "HomeNet"}} end
        function NetworkMgr:authenticateNetwork()
            auth_calls = auth_calls + 1
            return false, "should not be reached"
        end
        -- wpa_supplicant associates late, on the 3rd poll of the grace wait.
        local polls = 0
        function NetworkMgr:getCurrentNetwork()
            polls = polls + 1
            return polls >= 3 and {ssid = "HomeNet"} or nil
        end

        assert.is_true(NetworkMgr:reconnectOrShowNetworkMenu(nil, false))
        assert.is.same(0, auth_calls)   -- nothing in the list to authenticate against
        assert.is.same(1, obtain_ip_calls)
        assert.is_false(wasShown("No Wi-Fi networks found."))
    end)

    it("does not fire the cancel callback when connectivityCheck succeeds", function()
        -- closeQuietly's raison d'être: InfoMessage fires dismiss_callback on *every* close, so a
        -- successful connection must not be mistaken for a user cancellation and torn back down.
        local aborted_by_callback = false
        local widget = {dismiss_callback = function() aborted_by_callback = true end}
        function NetworkMgr:queryNetworkState()
            self.is_wifi_on, self.is_connected = true, true
        end
        function NetworkMgr:getCurrentNetwork() return {ssid = "HomeNet"} end

        NetworkMgr:connectivityCheck(1, nil, widget)

        assert.is_false(aborted_by_callback)
        assert.is_nil(widget.dismiss_callback)
        assert.is_false(NetworkMgr.pending_connection)
    end)

    teardown(function()
        local Device = require("device")
        -- Put the singleton back exactly as we found it, hasWifiManager included.
        Device.initNetworkManager = real_init_nm
        Device.hasWifiRestore = real_has_wifi_restore
        Device.hasWifiManager = real_has_wifi_manager
        package.loaded["ui/network/manager"] = nil
    end)
end)
