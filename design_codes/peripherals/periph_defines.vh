`ifndef PERIPH_DEFINES_VH
`define PERIPH_DEFINES_VH

// ============================================================
// PERIPHERAL MEMORY MAP  (matches the project document)
// ============================================================

`define UART_BASE       32'h4000_0000
`define SPI_BASE        32'h4000_1000
`define GPIO_BASE       32'h4000_2000
`define TIMER_BASE      32'h4000_3000
`define INTC_BASE       32'h4000_4000

`define NUM_APB_SLAVES  5

// APB slave index (= address bits [14:12])
`define SLV_UART        0
`define SLV_SPI         1
`define SLV_GPIO        2
`define SLV_TIMER       3
`define SLV_INTC        4


// ============================================================
// UART REGISTERS
// ============================================================

`define UART_TX_DATA    12'h000     // W : push byte into TX FIFO
`define UART_RX_DATA    12'h004     // R : pop byte from RX FIFO
`define UART_STATUS     12'h008     // R : status flags, W1C error bits
`define UART_CTRL       12'h00C     // RW: enables / interrupt enables
`define UART_BAUD_DIV   12'h010     // RW: clock cycles per bit

// UART_STATUS bits
`define UART_ST_TX_FULL     0
`define UART_ST_TX_EMPTY    1
`define UART_ST_RX_VALID    2       // RX FIFO not empty
`define UART_ST_RX_FULL     3
`define UART_ST_TX_BUSY     4       // shifter active
`define UART_ST_RX_OVERRUN  5       // W1C
`define UART_ST_FRAME_ERR   6       // W1C

// UART_CTRL bits
`define UART_CTRL_TX_EN     0
`define UART_CTRL_RX_EN     1
`define UART_CTRL_RX_IE     2       // irq when RX data available
`define UART_CTRL_TX_IE     3       // irq when TX FIFO empty


// ============================================================
// SPI REGISTERS
// ============================================================

`define SPI_TX_DATA     12'h000     // W : start an 8-bit transfer
`define SPI_RX_DATA     12'h004     // R : byte received by last transfer
`define SPI_CTRL        12'h008     // RW: mode, clock divider, CS, irq
`define SPI_STATUS      12'h00C     // R : busy, done (W1C)

// SPI_CTRL fields
`define SPI_CTRL_CPOL       0
`define SPI_CTRL_CPHA       1
`define SPI_CTRL_IE         2
`define SPI_CTRL_CS_MANUAL  3
`define SPI_CTRL_CS_LEVEL   4
// bits [15:8] = CLK_DIV : SCLK half-period in clock cycles (0 treated as 1)

// SPI_STATUS bits
`define SPI_ST_BUSY         0
`define SPI_ST_DONE         1       // W1C


// ============================================================
// GPIO REGISTERS
// ============================================================

`define GPIO_DIR        12'h000     // RW: 1 = output
`define GPIO_OUT        12'h004     // RW: output value
`define GPIO_IN         12'h008     // R : synchronized pin value
`define GPIO_IE         12'h00C     // RW: per-pin interrupt enable
`define GPIO_IP         12'h010     // R/W1C: per-pin interrupt pending
`define GPIO_TRIG       12'h014     // RW: 0 = rising edge, 1 = falling edge
`define GPIO_SAFE       12'h018     // RW: pins whose pending edge is a SAPMU safety event


// ============================================================
// TIMER REGISTERS
// ============================================================

`define TIMER_LOAD      12'h000     // RW: reload value (also loads VALUE)
`define TIMER_VALUE     12'h004     // R : current count
`define TIMER_CTRL      12'h008     // RW: enable / auto-reload / irq enable
`define TIMER_STATUS    12'h00C     // R/W1C: bit0 = expired
`define TIMER_PRESCALE  12'h010     // RW: count every (PRESCALE+1) clocks

`define TIMER_CTRL_EN       0
`define TIMER_CTRL_RELOAD   1
`define TIMER_CTRL_IE       2
`define TIMER_CTRL_ADAPT    3       // period from the SAPMU (see timer_apb.v)


// ============================================================
// INTERRUPT CONTROLLER REGISTERS
// ============================================================

`define INTC_IER        12'h000     // RW: per-source enable
`define INTC_IPR        12'h004     // R : pending sources
`define INTC_IAR        12'h008     // W1C: acknowledge edge-type sources
`define INTC_IVR        12'h00C     // R : {valid, ..., id of highest priority}
`define INTC_TYPE       12'h010     // RW: 1 = edge-triggered, 0 = level

// Interrupt source numbers (0 = highest priority)
`define IRQ_SRC_TIMER   0
`define IRQ_SRC_UART    1
`define IRQ_SRC_SPI     2
`define IRQ_SRC_GPIO    3

`endif
