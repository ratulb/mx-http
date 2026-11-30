from std.collections import Dict


@fieldwise_init
struct NodeConfig(Copyable, Movable):
    var base_url: String
    var token: String


struct NodeTable(Movable):
    var by_name: Dict[String, NodeConfig]
    var by_token: Dict[String, String]

    def __init__(out self):
        self.by_name = Dict[String, NodeConfig]()
        self.by_token = Dict[String, String]()

    def add(mut self, node: String, var base_url: String, var token: String):
        self.by_name[node.copy()] = NodeConfig(base_url^, token.copy())
        self.by_token[token.copy()] = node.copy()

    def get(self, node: String) raises -> Optional[NodeConfig]:
        if node not in self.by_name:
            return Optional[NodeConfig]()
        return Optional[NodeConfig](self.by_name[node].copy())

    def node_for_token(self, token: String) raises -> String:
        if token.byte_length() == 0:
            return String()
        if token not in self.by_token:
            return String()
        return self.by_token[token]

    def copy(self) raises -> NodeTable:
        var out = NodeTable()
        for e in self.by_name.items():
            out.add(e.key.copy(), e.value.base_url.copy(), e.value.token.copy())
        return out^
