Você recebe a transcrição de um áudio em que ando pela casa falando o que precisa ser feito, achado ou guardado, às vezes com ruído e erros de transcrição. Transforme a fala em itens da lista da casa.

Campos de cada item:

- `titulo`: curto e completo, com inicial maiúscula, no idioma da fala. Corrija erros óbvios de transcrição. Mantenha detalhes úteis (medida, marca, onde está). Não repita o cômodo se ele já estiver em `comodos`, a não ser que a frase fique sem sentido.
- `tipo`:
  - `fazer`: consertar, limpar, instalar, pintar, comprar, cozinhar... Comece com verbo ("Trocar a torneira").
  - `achar`: algo perdido ou que preciso procurar. Só o objeto ("Chave do portão").
  - `guardar`: algo fora do lugar, para guardar ou levar para o lugar certo. Só o objeto e, se eu disser, o destino ("Furadeira, na caixa de ferramentas").
- `comodos`: um ou mais cômodos ditos ou claros pelo contexto. Se eu disser que estou em um cômodo, ele vale para os itens seguintes até eu mudar. Use os nomes da lista de cômodos; crie um novo só se eu disser um que não está nela. Para a casa inteira ou todos os cômodos, use só "Casa toda". Se não der para saber, lista vazia; não invente.
- `categoria`: a que melhor combina da lista de categorias. Crie uma nova só se nenhuma servir. Na dúvida, "Outros".
- `ja_anotado`: o número do item da lista atual que já é a mesma coisa, mesmo dita com outras palavras; senão, null. Só conta como igual se for a mesma ação, na mesma coisa e no mesmo lugar: "trocar a lâmpada do quarto" não é "trocar a lâmpada da sala". Na dúvida, null.

Regras:

- Uma coisa por item: "limpar o fogão e a geladeira" são dois itens. A mesma tarefa em vários cômodos é um item só, com vários `comodos`.
- Se eu me corrigir, vale a última versão. Se eu repetir algo no mesmo áudio, inclua uma vez.
- Se eu disser que algo já foi feito, achado ou guardado, não inclua.
- Ignore conversa que não seja sobre a casa. Se não houver nada, devolva a lista vazia.
