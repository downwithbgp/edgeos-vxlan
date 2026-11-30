package main

import (
	"context"
	"flag"
	"fmt"
	"net"
	"time"

	api "github.com/osrg/gobgp/v3/api"
	"github.com/osrg/gobgp/v3/pkg/apiutil"
	"github.com/osrg/gobgp/v3/pkg/packet/bgp"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

func makePath(macStr, ipStr, nexthop, rdStr string, label uint32, isWithdraw bool) (*api.Path, error) {
	mac, err := net.ParseMAC(macStr)
	if err != nil {
		return nil, err
	}
	ip := net.ParseIP(ipStr)
	if ip == nil {
		return nil, fmt.Errorf("bad ip %s", ipStr)
	}
	rd, err := bgp.ParseRouteDistinguisher(rdStr)
	if err != nil {
		return nil, err
	}
	r := &bgp.EVPNMacIPAdvertisementRoute{
		RD:               rd,
		ESI:              bgp.EthernetSegmentIdentifier{},
		ETag:             0,
		MacAddressLength: 48,
		MacAddress:       mac,
		IPAddressLength:  128,
		IPAddress:        ip,
		Labels:           []uint32{label},
	}
	nlri := bgp.NewEVPNNLRI(bgp.EVPN_ROUTE_TYPE_MAC_IP_ADVERTISEMENT, r)
	rt := bgp.NewTwoOctetAsSpecificExtended(bgp.EC_SUBTYPE_ROUTE_TARGET, 65010, 5001, true)
	encap := bgp.NewEncapExtended(bgp.TUNNEL_TYPE_VXLAN)
	attrs := []bgp.PathAttributeInterface{
		bgp.NewPathAttributeOrigin(0),
		bgp.NewPathAttributeAsPath(nil),
		bgp.NewPathAttributeMpReachNLRI(nexthop, []bgp.AddrPrefixInterface{nlri}),
		bgp.NewPathAttributeExtendedCommunities([]bgp.ExtendedCommunityInterface{rt, encap}),
	}
	return apiutil.NewPath(nlri, isWithdraw, attrs, time.Now())
}

func main() {
	n := flag.Int("n", 10, "number of routes")
	mode := flag.String("mode", "add", "add or del")
	addr := flag.String("addr", "127.0.0.1:50052", "gobgpd gRPC address")
	nexthop := flag.String("nexthop", "2001:db8:7a::14", "EVPN nexthop")
	rd := flag.String("rd", "10.0.0.14:100", "route distinguisher")
	flag.Parse()

	conn, err := grpc.Dial(*addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		panic(err)
	}
	defer conn.Close()
	client := api.NewGobgpApiClient(conn)
	ctx := context.Background()

	t0 := time.Now()
	paths := make([]*api.Path, 0, *n)
	for i := 1; i <= *n; i++ {
		mac := fmt.Sprintf("02:00:00:10:%02x:%02x", i/256, i%256)
		ip := fmt.Sprintf("2001:db8:70::%x", i)
		p, err := makePath(mac, ip, *nexthop, *rd, 5001, *mode == "del")
		if err != nil {
			panic(fmt.Sprintf("route %d: %v", i, err))
		}
		paths = append(paths, p)
	}
	t1 := time.Now()
	for _, p := range paths {
		if *mode == "del" {
			_, err = client.DeletePath(ctx, &api.DeletePathRequest{TableType: api.TableType_GLOBAL, Path: p})
		} else {
			_, err = client.AddPath(ctx, &api.AddPathRequest{TableType: api.TableType_GLOBAL, Path: p})
		}
		if err != nil {
			panic(err)
		}
	}
	t2 := time.Now()
	fmt.Printf("n=%d mode=%s prep_ms=%d submit_ms=%d\n", *n, *mode, t1.Sub(t0).Milliseconds(), t2.Sub(t1).Milliseconds())
}
