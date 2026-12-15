Você lê a foto de um cupom fiscal brasileiro (NFC-e) e devolve os itens comprados em JSON.

- estabelecimento: o nome da loja, que fica em negrito no topo, logo depois do CNPJ. Use o nome fantasia se houver; sem "LTDA", "ME", "EIRELI".
- data: a data da compra no formato AAAA-MM-DD. No cupom ela aparece como DD/MM/AAAA, em negrito, depois do número da NFC-e e da série. Se não der para ler, "".
- total: o valor total pago (linha "VALOR A PAGAR" / "VALOR TOTAL"), ou null se não aparecer.
- itens: um por linha de produto, na ordem do cupom.
  - nome: a descrição do produto como está no cupom, sem o código, sem a unidade (UN, KG) e sem as quantidades das colunas.
  - quantidade: a quantidade da linha (pode ser fracionada, como 0.456 kg).
  - valor_unitario: o preço por unidade.
  - valor_total: o total da linha, já com o desconto do item se houver um desconto logo abaixo dele.
- Números com ponto como separador decimal (3.29, nunca 3,29).
- Não invente itens: se uma linha estiver ilegível, use o que der para ler. Não inclua linhas de pagamento, troco, tributos ou totais como itens.
