# Núcleo RV64I Multiciclo

Este projeto contém uma implementação em Verilog do núcleo `MODULE_RISC_V`,
um processador RV64I inteiro, dividido em ciclos de execução e barramento.
O projeto foi preparado como projeto Vivado
para uma placa Digilent Basys3 (`xc7a35tcpg236-1`, Board Part
`digilentinc.com:basys3:part0:1.2`) e usa como arquivo-fonte principal:

```text
RISCV.srcs/sources_1/new/MODULE_RISC_V.v
```

## Visão geral

O núcleo mantém 32 registradores de 64 bits, incluindo `x0`, que é fixado em
zero. A implementação usa um sinal de estado com quatro fases:

| Estado | Função |
|---|---|
| `FETCH` | Solicita e recebe a próxima instrução de 32 bits |
| `EXEC` | Decodifica e executa a instrução |
| `LOAD` | Aguarda a conclusão de uma leitura de dados |
| `STORE` | Aguarda a conclusão de uma escrita de dados |

Os acessos à memória são byte-addressed. O barramento de dados fornece uma
palavra alinhada de 64 bits por leitura e usa máscaras de bytes (`dmem_wstrb`)
para escritas parciais.

## Arquitetura implementada

### Instruções suportadas

| Tipo | Instruções |
|---|---|
| U | `LUI`, `AUIPC` |
| J | `JAL` |
| I | `JALR` |
| B | `BEQ`, `BNE`, `BLT`, `BGE`, `BLTU`, `BGEU` |
| Loads | `LB`, `LH`, `LW`, `LD`, `LBU`, `LHU`, `LWU` |
| Stores | `SB`, `SH`, `SW`, `SD` |
| OP-IMM | `ADDI`, `SLTI`, `SLTIU`, `XORI`, `ORI`, `ANDI`, `SLLI`, `SRLI`, `SRAI` |
| OP | `ADD`, `SUB`, `SLL`, `SLT`, `SLTU`, `XOR`, `SRL`, `SRA`, `OR`, `AND` |
| RV64I de 32 bits | `ADDIW`, `SLLIW`, `SRLIW`, `SRAIW`, `ADDW`, `SUBW`, `SLLW`, `SRLW`, `SRAW` |
| Memória / sistema | `FENCE`, `FENCE.I`, `ECALL`, `EBREAK` |

O campo `funct7` é validado para as instruções que exigem um identificador
exato. Instruções desconhecidas ou combinações inválidas geram uma trap.

Não há implementação das extensões `M`, `A`, `F`, `D` ou `V`, nem suporte a
CSR, privilégio de máquina, interrupções ou contexto externo de exceção.

## Interfaces

### Parâmetro

| Nome | Tipo | Padrão | Descrição |
|---|---:|---:|---|
| `RESET_PC` | 64 bits | `0` | Endereço inicial do contador de programa |

### Entradas e saídas

| Porta | Direção | Largura | Descrição |
|---|---|---:|---|
| `clk` | entrada | 1 | Clock síncrono |
| `rst` | entrada | 1 | Reset síncrono ativo em nível alto |
| `imem_valid` | saída | 1 | Indica uma leitura de instrução válida |
| `imem_addr` | saída | 64 | Endereço da instrução |
| `imem_rdata` | entrada | 32 | Instrução recebida |
| `imem_ready` | entrada | 1 | Confirma a leitura da instrução |
| `dmem_valid` | saída | 1 | Indica uma operação de dados válida |
| `dmem_write` | saída | 1 | `0`: leitura; `1`: escrita |
| `dmem_addr` | saída | 64 | Endereço efetivo da operação |
| `dmem_wdata` | saída | 64 | Dados alinhados a serem escritos |
| `dmem_wstrb` | saída | 8 | Máscara de byte da escrita |
| `dmem_rdata` | entrada | 64 | Palavra alinhada de 64 bits lida |
| `dmem_ready` | entrada | 1 | Confirma leitura ou escrita de dados |
| `halted` | saída | 1 | Núcleo parado por trap |
| `trap` | saída | 1 | Uma trap ocorreu |
| `trap_cause` | saída | 64 | Código padronizado da trap |
| `trap_value` | saída | 64 | Endereço ou instrução associada à trap |
| `program_counter` | saída | 64 | Valor atual do PC |

## Protocolo de memória

### Busca de instruções

`imem_valid` permanece ativo durante `FETCH`. O endereço deve estar alinhado
a 32 bits: caso contrário, o núcleo gera uma trap de endereço de instrução
desalinhado.

Cada transferência ocorre no ciclo em que `imem_ready` está em nível alto.
Uma instrução recebida passa para `EXEC` no mesmo clock.

### Dados

Em uma carga, o endereço efetivo é formado por `rs1 + immediato I`. Em uma
store, é formado por `rs1 + immediato S`. O núcleo exige alinhamento de acordo
com o tamanho do acesso:

| Funct3 | Operação | Alinhamento |
|---|---|---|
| `000` | `LB` / `SB` | Byte |
| `001` | `LH` / `SH` | 2 bytes |
| `010` | `LW` / `SW` | 4 bytes |
| `011` | `LD` / `SD` | 8 bytes |

Os dados lidos devem chegar em `dmem_rdata` como a palavra alinhada de 64 bits
que contém o endereço solicitado. Para um endereço não alinhado dentro da
palavra, o núcleo usa o campo `dmem_addr[2:0]` para deslocar o resultado antes
da extensão apropriada.

## Traps

Quando `trap` e `halted` são ativados, o núcleo interrompe a execução e não
continua até ser submetido a reset.

| Causa | Código | `trap_value` |
|---|---:|---|
| Acesso à instrução desalinhado | `0` | Alvo ou PC inválido |
| Instrução ilegal | `2` | Instrução de 32 bits |
| Breakpoint | `3` | PC atual |
| Acesso de carga desalinhado | `4` | Endereço efetivo |
| Acesso de store desalinhado | `6` | Endereço efetivo |
| Environment call | `11` | Zero |

## Reset

Um reset síncrono em nível alto limpa:

- contador de programa;
- estado para `FETCH`;
- registradores `x0` a `x31`;
- sinalização de `halted`, `trap` e seus campos associados;
- registradores internos do barramento.

O PC após reset é definido por `RESET_PC`.

## Instanciando o núcleo

Exemplo mínimo de integração:

```verilog
MODULE_RISC_V #(
    .RESET_PC(64'h0000_0000)
) cpu (
    .clk            (clk),
    .rst            (rst),

    .imem_valid     (imem_valid),
    .imem_addr      (imem_addr),
    .imem_rdata     (imem_rdata),
    .imem_ready     (imem_ready),

    .dmem_valid     (dmem_valid),
    .dmem_write     (dmem_write),
    .dmem_addr      (dmem_addr),
    .dmem_wdata     (dmem_wdata),
    .dmem_wstrb     (dmem_wstrb),
    .dmem_rdata     (dmem_rdata),
    .dmem_ready     (dmem_ready),

    .halted         (halted),
    .trap           (trap),
    .trap_cause     (trap_cause),
    .trap_value     (trap_value),
    .program_counter(program_counter)
);
```

A integração requer dois componentes externos:

1. uma memória ou controlador que forneça instruções em `imem_rdata`;
2. uma memória ou periférico que implemente `dmem_ready`, leitura e máscaras
   de escrita em `dmem_wstrb`.

## Abrindo no Vivado

Abra o projeto existente:

```text
RISCV.xpr
```

O projeto está configurado para Vivado 2025.2 e para a Basys3.
Como o módulo não inclui uma top-level completa de placa nem um arquivo de
restrições, ele precisa ser integrado a uma top-level e a memória antes da
síntese do projeto completo.
