from mojobox.http_contract import run_http_contract, run_http_in_contract

from mx_http.simnet import SimInbound, SimNet


def main() raises:
    var client = SimNet()
    run_http_contract(client)
    var inbound = SimInbound()
    run_http_in_contract(inbound)
    print("SimNet/SimInbound: http contract passed")
