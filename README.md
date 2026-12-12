# PraiaPedido — Comanda Digital & Gestão para Barracas de Praia

Aplicação web **mobile-first** com visual estilo aplicativo financeiro, 3 paletas selecionáveis (**Mar**, **Pôr do sol** e **Areia e oceano**), 100% autocontida e pronta para deploy na **Vercel** com schema preparado para **Supabase**.

## Como Abrir Agora

Abra [index.html](./index.html) diretamente no navegador (Chrome, Edge, Safari ou celular) — não precisa instalar Node.js nem pacotes.

## Telas do Aplicativo

1. **Cliente**
   - Acesso por **QR Code** (leitura direta via URL `?qr=...`), **Guarda-Sol + PIN de 4 dígitos** ou mapa de demonstração.
   - Identificação por **Nome/Apelido + Celular com DDD** e suporte a várias pessoas na mesma mesa.
   - Cardápio limpo sem fotos com busca instantânea, controle de estoque (aviso de últimas unidades / esgotado) e opção **"Dividir com a mesa"** por item.
   - **Privacidade de preços**: todos os valores em `R$` ficam ocultos na tela inicial, na barra de envio e na aba **Comanda**.
   - Atalhos rápidos para **Chamar garçom** e **Pedir a conta**.

2. **Atendente**
   - Abas **Entregar**, **Chamados** e **Comandas**.
   - Abertura de guarda-sol com geração instantânea de **QR Code real escaneável (ISO/IEC 18004)** + **PIN de 4 dígitos**.
   - Lançamento manual de pedidos pelo garçom, troca de guarda-sol (`Trocar GS`), cancelamento com motivo obrigatório (com estorno automático de estoque), e encerramento de mesas vazias.
   - Fechamento por pessoa ou conta inteira com **taxa opcional de 10% (liga/desliga)**, divisor por número de pessoas e escolha da forma de pagamento (**Pix**, **Cartão**, **Dinheiro**).

3. **Cozinha e Bar (KDS)**
   - Fila FIFO (mais antigo primeiro) com cronômetro ao vivo (destaque vermelho após 10 min), separação automática por setor (**Bar** e **Cozinha**), abas **Em preparo** / **Prontos hoje** e alerta sonoro automático (Web Audio API) com sincronização entre abas.

4. **Gestão**
   - **Financeiro**: faturamento, lucro bruto, margem, ticket médio, serviço (10%), valor em aberto, gráfico clicável por dia/hora, receita por categoria, formas de pagamento, horários de pico e itens mais lucrativos.
   - **Estoque**: alertas de estoque baixo e esgotado, movimentações (entrada, perda, ajuste), histórico recente e reposição sugerida com 1 toque.
   - **Cardápio e mesas**: cor padrão da barraca, nome, quantidade de guarda-sóis e cadastro/edição completa de itens com preço de venda, custo, margem e estoque.

## Comandas Pré-Carregadas na Demonstração
- **Guarda-sol 15** — PIN `8558` (Lucas e Pedro)
- **Guarda-sol 04** — PIN `3192` (Mariana — pedido >10 min no KDS e chamado de garçom ativo)
