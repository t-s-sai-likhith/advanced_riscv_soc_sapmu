# =============================================================================
# soc_defs.inc  -  SoC memory map and register definitions
#                  (.include "soc_defs.inc" at the top of a program)
# =============================================================================

.equ DMEM_BASE,      0x20000000
.equ STACK_TOP,      0x20001000          # 4 KB DMEM, stack grows down

# ---------------- UART  0x4000_0000 ----------------
.equ UART_BASE,      0x40000000
.equ UART_TX_DATA,   0x00
.equ UART_RX_DATA,   0x04
.equ UART_STATUS,    0x08
.equ UART_CTRL,      0x0C
.equ UART_BAUD_DIV,  0x10
.equ UART_TX_FULL,   0x01                # STATUS bits
.equ UART_RX_VALID,  0x04
.equ UART_RX_IE,     0x04                # CTRL bits
.equ UART_EN,        0x03

# ---------------- SPI   0x4000_1000 ----------------
.equ SPI_BASE,       0x40001000
.equ SPI_TX_DATA,    0x00
.equ SPI_RX_DATA,    0x04
.equ SPI_CTRL,       0x08
.equ SPI_STATUS,     0x0C
.equ SPI_BUSY,       0x01

# ---------------- GPIO  0x4000_2000 ----------------
.equ GPIO_BASE,      0x40002000
.equ GPIO_DIR,       0x00
.equ GPIO_OUT,       0x04
.equ GPIO_IN,        0x08
.equ GPIO_IE,        0x0C
.equ GPIO_IP,        0x10
.equ GPIO_TRIG,      0x14
.equ GPIO_SAFE,      0x18                # SAPMU safety-event pin mask

# ---------------- TIMER 0x4000_3000 ----------------
.equ TIMER_BASE,     0x40003000
.equ TIMER_LOAD,     0x00
.equ TIMER_VALUE,    0x04
.equ TIMER_CTRL,     0x08
.equ TIMER_STATUS,   0x0C
.equ TIMER_PRESCALE, 0x10
.equ TIMER_EN,       0x01                # CTRL bits
.equ TIMER_RELOAD,   0x02
.equ TIMER_IE,       0x04
.equ TIMER_ADAPT,    0x08                # period from the SAPMU

# ---------------- INTC  0x4000_4000 ----------------
.equ INTC_BASE,      0x40004000
.equ INTC_IER,       0x00
.equ INTC_IPR,       0x04
.equ INTC_IAR,       0x08
.equ INTC_IVR,       0x0C
.equ INTC_TYPE,      0x10
.equ IRQ_TIMER,      0                   # INTC source numbers
.equ IRQ_UART,       1
.equ IRQ_SPI,        2
.equ IRQ_GPIO,       3

# ---------------- CPU CSR bits ----------------
.equ MIE_MEIE,       0x800               # mie: machine external interrupt enable
.equ MSTATUS_MIE,    0x8                 # mstatus: global interrupt enable
