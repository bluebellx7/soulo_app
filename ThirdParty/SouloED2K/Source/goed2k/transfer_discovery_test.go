package goed2k

import (
	"path/filepath"
	"testing"

	"github.com/monkeyWie/goed2k/disk"
	"github.com/monkeyWie/goed2k/protocol"
)

func TestScarceED2KPeerKeepsSourceRequestDeadline(t *testing.T) {
	settings := NewSettings()
	settings.EnableDHT = false
	session := NewSession(settings)
	path := filepath.Join(t.TempDir(), "partial.bin")
	hash, _ := protocol.HashFromData([]byte("x"))
	_, err := session.AddTransferWithHandler(hash, 1, disk.NewDesktopFileHandler(path))
	if err != nil {
		t.Fatal(err)
	}
	defer session.RemoveTransfer(hash, false)
	transfer := session.LookupTransfer(hash)
	peer, _ := protocol.EndpointFromString("127.0.0.1", 4662)
	if err := transfer.AddPeer(peer, int(PeerServer)); err != nil {
		t.Fatal(err)
	}
	if status := transfer.GetStatus(); status.NumPeers != 1 || status.ConnectedPeers != 0 {
		t.Fatal("a discovered peer must not be counted as an established socket")
	}
	UpdateCachedTime()
	statistics := NewStatistics()
	transfer.SecondTick(&statistics, 10)
	serverDeadline, kadDeadline := transfer.nextSourcesRequest, transfer.nextDHTRequest
	currentCachedTime.Add(10)
	defer UpdateCachedTime()
	transfer.SecondTick(&statistics, 10)
	if transfer.nextSourcesRequest != serverDeadline || transfer.nextDHTRequest != kadDeadline {
		t.Fatalf("discovery deadlines moved from %d/%d to %d/%d on one tick",
			serverDeadline, kadDeadline, transfer.nextSourcesRequest, transfer.nextDHTRequest)
	}

	now := CurrentTime()
	transfer.nextSourcesRequest = now + Minutes(1)
	transfer.nextDHTRequest = now + Minutes(2)
	transfer.SecondTick(&statistics, 10)
	if transfer.nextSourcesRequest <= now || transfer.nextSourcesRequest > now+Seconds(10) ||
		transfer.nextDHTRequest <= now || transfer.nextDHTRequest > now+Minutes(1) {
		t.Fatal("scarce peers should shorten long deadlines while retaining a minimum interval")
	}
}
